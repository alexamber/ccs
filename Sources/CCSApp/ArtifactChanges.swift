import AppKit

struct ArtifactStamp: Codable, Equatable {
    let inode: ino_t
    let mode: mode_t
    let size: off_t
    let seconds: Int
    let nanos: Int

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(info)
    }

    init(_ info: stat) {
        inode = info.st_ino; mode = info.st_mode; size = info.st_size
        seconds = info.st_mtimespec.tv_sec; nanos = info.st_mtimespec.tv_nsec
    }
}

/// Compare the source the reader already has with the current source on disk.
/// Never retain another copy on disk or diff an incomplete reader window.
struct ArtifactChanges {
    struct Line {
        let added: Bool
        let number: Int
        let text: String
    }
    let lines: [Line]
    let summary: String

    init(before: String, after: String) {
        let old = before.components(separatedBy: "\n"), new = after.components(separatedBy: "\n")
        // Swift's collection difference can be quadratic for unrelated files.
        guard old.count <= 1000, new.count <= 1000 else {
            lines = []
            summary = "This file has too many lines to compare."
            return
        }
        let changes = new.difference(from: old)
        var removed = IndexSet(), inserted = IndexSet()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result = [Line]()
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if removed.contains(i) {
                result.append(Line(added: false, number: i + 1, text: old[i]))
                i += 1
            } else if inserted.contains(j) {
                result.append(Line(added: true, number: j + 1, text: new[j]))
                j += 1
            } else { i += 1; j += 1 }
        }
        lines = result
        summary = result.isEmpty ? "The file changed on disk. Its text is unchanged."
            : "Source lines    − \(removed.count) removed    + \(inserted.count) added"
    }

    func present(_ url: URL, in window: NSWindow, updated: Bool, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = url.lastPathComponent + " changed"
        alert.informativeText = summary
        if updated { alert.addButton(withTitle: "Done") }
        else {
            alert.addButton(withTitle: "Reload")
            alert.addButton(withTitle: "Keep Reading").keyEquivalent = "\u{1b}"
        }
        if !lines.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 490, height: 245)
            scroll.borderType = .bezelBorder
            let text = scroll.documentView as! NSTextView
            text.isEditable = false
            text.textContainerInset = NSSize(width: 6, height: 6)
            text.setAccessibilityLabel("Removed and added source lines")
            let result = NSMutableAttributedString()
            for line in lines {
                let sign = line.added ? "+" : "−"
                let color = line.added ? NSColor.systemGreen : NSColor.systemRed
                result.append(NSAttributedString(string: "\(sign) \(line.number)  \(line.text)\n", attributes: [
                    .foregroundColor: NSColor.labelColor, .backgroundColor: color.withAlphaComponent(0.13),
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                ]))
            }
            text.textStorage?.setAttributedString(result)
            alert.accessoryView = scroll
        }
        alert.beginSheetModal(for: window) { answer in
            completion(answer == .alertFirstButtonReturn)
        }
    }
}
