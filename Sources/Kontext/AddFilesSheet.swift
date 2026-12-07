import KontextCore
import SwiftUI

/// Shown after scanning what the user added: choose file types and a size limit.
/// The choice is remembered for next time.
struct AddFilesSheet: View {
    @Environment(AppModel.self) private var model
    let pending: PendingAdd

    @State private var excluded: Set<String> = []
    @State private var limitEnabled = true
    @State private var limitMB = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add to Library").font(.title2.bold())
            Text("Found \(pending.files.count) supported files (\(bytes(totalSize))). Choose what to index.")
                .foregroundStyle(.secondary)

            List {
                ForEach(pending.summaries) { s in
                    Toggle(isOn: binding(for: s.fileExtension)) {
                        HStack {
                            Text(".\(s.fileExtension)").font(.body.monospaced())
                            Spacer()
                            Text("\(s.count) files · \(bytes(s.totalSize))")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 140, maxHeight: 260)

            HStack {
                Button("Select All") { excluded = [] }
                Button("Select None") { excluded = Set(pending.summaries.map(\.fileExtension)) }
            }
            .controlSize(.small)

            HStack {
                Toggle("Skip files larger than", isOn: $limitEnabled)
                TextField("MB", value: $limitMB, format: .number)
                    .frame(width: 70)
                    .disabled(!limitEnabled)
                Text("MB")
                if limitEnabled, tooLarge > 0 {
                    Text("(\(tooLarge) skipped)").foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack {
                Text("\(selected.count) files will be indexed").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { model.pendingAdd = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Add \(selected.count) Files") { model.confirmAdd(pending, options: options) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            excluded = model.ingestOptions.excludedExtensions
            if let max = model.ingestOptions.maxFileSize {
                limitEnabled = true
                limitMB = Int(max / 1_048_576)
            } else {
                limitEnabled = false
            }
        }
    }

    private var options: IngestOptions {
        IngestOptions(excludedExtensions: excluded,
                      maxFileSize: limitEnabled ? Int64(max(limitMB, 1)) * 1_048_576 : nil)
    }
    private var selected: [ScannedFile] { pending.files.filter(options.allows) }
    private var totalSize: Int64 { pending.files.reduce(0) { $0 + $1.size } }
    private var tooLarge: Int {
        let limit = Int64(max(limitMB, 1)) * 1_048_576
        return pending.files.filter { !excluded.contains($0.fileExtension) && $0.size > limit }.count
    }

    private func binding(for ext: String) -> Binding<Bool> {
        Binding(get: { !excluded.contains(ext) },
                set: { on in if on { excluded.remove(ext) } else { excluded.insert(ext) } })
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
