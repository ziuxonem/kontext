<p align="center"><img src="pics/icon.png" width="128" height="128" alt="Kontext icon: lines of text with a yellow lens that makes one highlighted word stand out"></p>

<h1 align="center">Kontext</h1>

<p align="center"><em>Kontext</em> is German for “context”: every search result opens at the page where it was found, with the words highlighted in place.</p>

A fast full-text search app for your documents on macOS: PDFs, scans and photos, notes and emails. It is pure Swift/SwiftUI with no third-party dependencies, and everything stays on your Mac. Text recognition runs on-device with Apple's Vision framework, and the index is a local SQLite database.

**Search never opens a file.** Text, word positions and OCR are extracted once, when a file is added. Each keystroke is then a single query against the index, a few milliseconds even across tens of thousands of pages, and highlighting reads only the page on screen.

## Features

### Search
- **As you type,** across every page of every document in the library, ranked by relevance (BM25), with the matching words marked in each snippet.
- **Query syntax:** `word word` (both), `"exact phrase"`, `pre*` (prefix), `a OR b`, `-word` or `NOT word` (exclude), `a NEAR/5 b` (within 5 words). Case and accents don't matter (`cafe` finds “Café”).
- **Results grouped by document,** with the page number, or for emails whether the match is in the message or an attachment.

### Viewing
- **PDFs and images open at the matching page** with every match highlighted, including scanned pages and photos, where the highlights come from the OCR word positions.
- **↑ and ↓ in the floating bar** jump between pages that match. Text files, notes and emails are highlighted too.
- **Emails** show subject, sender, recipients and date above the highlighted body. Attachments open with a click, and ‹ › step through the text of PDF and text attachments.

### Window and layout
- **No title bar.** The content reaches the top edge, the traffic lights sit in the sidebar, and the window follows light and dark mode.
- **Sidebar** with the library switcher, buttons for Network Sharing, Find Duplicates and Add Files, a search field (⌘F, Esc clears it) and a status line. Hide it with ⌃⌘S or its button. It keeps the width you drag it to.
- **Folder tree** of the library as it is on disk. A click selects (and opens a file in the viewer), a double-click or Return opens a folder or opens a file in its default app, and ← → collapse and expand. Mail folders show subjects instead of file numbers, newest first.

### Libraries
- **Separate libraries,** for example Research Papers, Personal and Mail, each with its own index, watched folders and settings. Search covers the current library only. Switch with the sidebar menu or ⌘1 to ⌘9.
- **Compact index.** Word positions are stored as one compressed block per page (about 6 bytes a word), so 30,000 pages of papers take about 250 MB.

### Adding and watching folders
- **Add files or whole folders** (⌘O or drag them in). Kontext first lists the file types it found with their counts and sizes, so you can leave some out (CSV, say) and skip files above a size limit. The choice is remembered per library.
- **Supported:** PDF (text layer, or OCR for scanned pages), images (PNG, JPEG, HEIC, TIFF and more, through OCR), text, Markdown, CSV, RTF, HTML, and email (`.eml`, Apple Mail's `.emlx`). Text files in any encoding are read.
- **Watch a folder** (the 👁 on a folder row, or right-click → Watch Folder for Changes): new and changed files are indexed and deleted ones removed within seconds, and changes made while Kontext was closed are caught up at launch. Unchanged files are recognized by size and date without being read.

### Email
- **MailMate, Apple Mail or saved `.eml` files.** Kontext indexes subject, sender, recipients, date and body. HTML-only mail is converted to text, and the text of PDF and text attachments is searchable too.
- **Point it at the mail store** (for MailMate, `~/Library/Application Support/MailMate/Messages`) and watch the folder, so new mail is indexed as it arrives.

### Files
- **Finder-like keys.** Return opens the selected file in its default app, and ⌫ or ⌦ moves it to the Trash, with an Undo banner (⌘Z) that puts it back.
- **Right-click** for Open in Default App, Show in Finder, Move To… (the index follows the file) and Remove from Library.

### Finding duplicates
- **Find Duplicates** (⇧⌘D) lists identical files and files with the same text (a re-saved PDF, an exported copy) in the current library, with the space you'd free.
- **Click a file to compare it** in the viewer. Keep Only This One moves the other copies to the Trash. Return opens and ⌫ trashes here too.

### Network sharing
- **Search from your iPhone or iPad.** Share chosen libraries from the Network Sharing sheet, then open the address in Safari on any device on the same network. Search, view pages with highlights, and open or save the original files.
- **Made for the phone.** Swipe through pages and add it to the Home Screen. On a wider screen, results and page sit side by side.
- **Read-only, behind an access code.** Only indexed documents of the shared libraries can be reached, and wrong codes are slowed down. New Code signs every device out. The connection is plain HTTP, so share only on networks you trust.

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Search | ⌘F, Esc to clear |
| Add files or folders | ⌘O |
| Open in default app / Move to Trash / Undo | Return / ⌫ or ⌦ / ⌘Z |
| Collapse / expand folder | ← / → |
| Switch library | ⌘1 … ⌘9 |
| Hide or show sidebar | ⌃⌘S |
| Find duplicates | ⇧⌘D |

## Command line

`kontext-cli` uses the same libraries as the app: `index`, `search`, `duplicates`, `stats`, `libraries`, `new-library`, `delete-library` and `serve` (network sharing without the app). Pick a library with `KONTEXT_LIBRARY="Research Papers"`.

```sh
swift run -Xswiftc -module-cache-path -Xswiftc ~/may/app/swift-module-cache kontext-cli search '"net income" OR tax* -draft'
```

## Download

Get the latest `Kontext-<version>.zip` from [Releases](https://github.com/ziuxonem/kontext/releases), unzip it and move `Kontext.app` to Applications. Kontext isn't notarized by Apple, so macOS blocks the first launch. To allow it, open System Settings → Privacy & Security and click **Open Anyway**. Or run `xattr -dr com.apple.quarantine /Applications/Kontext.app` once.

## Requirements

- macOS 14 or later
- Xcode command line tools (Swift 6 toolchain)

## Build

```sh
./build.sh
```

This builds Kontext, installs it to `/Applications` (quitting the running copy first) and launches it. No app bundle is left in the project folder.

The build uses a shared Swift module cache at `~/may/app/swift-module-cache`, which is created if missing. Edit `build.sh` to put it somewhere else. If a code-signing certificate named "Kontext Local Signing" is in your login keychain, the app is signed with it, which keeps macOS's folder permissions across rebuilds. Otherwise it is signed ad hoc.

`scripts/test.sh` runs the tests (it also works with only the command line tools installed). `scripts/release.sh` builds one universal app for Apple silicon and Intel, signs it ad hoc and zips it to `.build/dist/Kontext-<version>.zip`. The version comes from `Resources/Info.plist`. `scripts/make_icon.swift` redraws the icon.

The index of each library is in `~/Library/Application Support/Kontext/`.

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md). You may use, change and share Kontext for any non-commercial purpose. Commercial use is not permitted.
