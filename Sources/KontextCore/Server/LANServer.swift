import Foundation
import Network

/// A library offered to other devices.
public struct SharedLibrary: Sendable {
    public let id: String
    public let name: String
    public let database: Database

    public init(id: String, name: String, database: Database) {
        self.id = id
        self.name = name
        self.database = database
    }
}

/// Read-only web server for the local network: a browser search UI plus a small JSON API.
/// Every request except the login page needs the access code (cookie, `key` query, or
/// `X-Kontext-Key` header). Documents are looked up by id in a shared library's index only,
/// so no other file on the Mac can be reached.
public final class LANServer: @unchecked Sendable {
    public let accessKey: String
    private let requestedPort: UInt16
    private let libraries: @Sendable () -> [SharedLibrary]
    private var listener: NWListener?
    private let stateQueue = DispatchQueue(label: "kontext.lan.listener")

    /// `port` 0 picks a free port (used by tests).
    public init(port: UInt16, accessKey: String, libraries: @escaping @Sendable () -> [SharedLibrary]) {
        self.requestedPort = port
        self.accessKey = accessKey
        self.libraries = libraries
    }

    /// Starts listening on all interfaces; returns the port once ready.
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let port: NWEndpoint.Port = requestedPort == 0 ? .any : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        let l = try NWListener(using: params, on: port)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let once = ResumeOnce()   // state updates arrive on the serial stateQueue
            l.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    cont.resume(returning: l.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    once.done = true
                    l.cancel()
                    cont.resume(throwing: error)
                case .cancelled:
                    once.done = true
                    cont.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            l.start(queue: stateQueue)
        }
    }

    private final class ResumeOnce: @unchecked Sendable { var done = false }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    deinit { stop() }

    // MARK: - Connections

    private func handle(_ c: NWConnection) {
        c.start(queue: .global(qos: .userInitiated))
        receive(c, buffer: Data())
        // Drop connections that never send a complete request.
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak c] in c?.cancel() }
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self else { c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let request = HTTPRequest(head: buf[..<end.lowerBound])
                let response = request.map(self.respond) ?? .text("Bad request", status: 400)
                self.send(response, on: c, headOnly: request?.method == "HEAD")
            } else if error != nil || complete || buf.count > 65_536 {
                c.cancel()
            } else {
                self.receive(c, buffer: buf)
            }
        }
    }

    private func send(_ response: HTTPResponse, on c: NWConnection, headOnly: Bool) {
        let work = {
            c.send(content: response.serialized(headOnly: headOnly), completion: .contentProcessed { _ in c.cancel() })
        }
        if response.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + response.delay, execute: work)
        } else {
            work()
        }
    }

    // MARK: - Auth + routing

    static let cookieName = "kontext_key"

    func isAuthorized(_ r: HTTPRequest) -> Bool {
        let offered = r.cookies[Self.cookieName] ?? r.headers["x-kontext-key"] ?? r.query["key"] ?? ""
        return Self.constantTimeEqual(offered, accessKey)
    }

    func respond(_ r: HTTPRequest) -> HTTPResponse {
        guard r.method == "GET" || r.method == "HEAD" else { return .text("Method not allowed", status: 405) }

        if r.path == "/login" {
            let code = (r.query["key"] ?? "").trimmingCharacters(in: .whitespaces)
            guard Self.constantTimeEqual(code.uppercased(), accessKey) else {
                var res = HTTPResponse.html(WebApp.login(error: code.isEmpty ? nil : "Wrong access code"),
                                            status: code.isEmpty ? 200 : 401)
                if !code.isEmpty { res.delay = 1 }
                return res
            }
            let cookie = "\(Self.cookieName)=\(accessKey); Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000"
            return .redirect("/", headers: [("Set-Cookie", cookie)])
        }

        guard isAuthorized(r) else {
            if r.path == "/" { return .html(WebApp.login(error: nil)) }
            var res = HTTPResponse.json(["error": "unauthorized"], status: 401)
            res.delay = 0.5
            return res
        }
        // A link that carries the code: store it in a cookie and drop it from the address bar.
        if r.path == "/", r.query["key"] != nil {
            let cookie = "\(Self.cookieName)=\(accessKey); Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000"
            return .redirect("/", headers: [("Set-Cookie", cookie)])
        }
        return LANRoutes(libraries: libraries()).respond(r)
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !y.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    // MARK: - Helpers

    /// A random code from an alphabet without look-alike characters (0/O, 1/I/L).
    public static func makeAccessKey(length: Int = 10) -> String {
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(rng.next() % UInt64(alphabet.count))] })
    }

    /// IPv4 addresses of this Mac on its network interfaces (Wi-Fi, Ethernet), for showing the URL.
    public static func localAddresses() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(cString: host))
            }
        }
        return out
    }
}
