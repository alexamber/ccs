import AppKit

/// Capture the clicked URL when the menu opens. A search result can move or
/// disappear while the user is deciding which action to take.
final class FileContextMenu: NSMenu {
    let url: URL
    private let pasteboard: NSPasteboard

    init?(url: URL?, folder: Bool = false, including commands: NSMenu? = nil, pasteboard: NSPasteboard = .general) {
        guard let url, url.isFileURL else { return nil }
        self.url = url
        self.pasteboard = pasteboard
        super.init(title: url.lastPathComponent)
        for item in commands?.items ?? [] {
            if let command = item.copy() as? NSMenuItem { addItem(command) }
        }
        if !items.isEmpty { addItem(.separator()) }
        addItem(withTitle: "Copy", action: #selector(copyFile), keyEquivalent: "").target = self
        addItem(withTitle: folder ? "Copy Folder Name" : "Copy Filename", action: #selector(copyName), keyEquivalent: "").target = self
        addItem(withTitle: "Copy Path", action: #selector(copyPath), keyEquivalent: "").target = self
        addItem(.separator())
        addItem(withTitle: "Reveal in Finder", action: #selector(reveal), keyEquivalent: "").target = self
    }

    required init(coder: NSCoder) { fatalError() }

    private var changeArtifact: ((URL, Bool) -> Void)?

    func addArtifactActions(kept: Bool, listed: Bool, change: @escaping (URL, Bool) -> Void) {
        changeArtifact = change
        addItem(.separator())
        if !kept {
            addItem(withTitle: "Keep as Artifact", action: #selector(keepArtifact), keyEquivalent: "").target = self
        }
        if kept || listed {
            addItem(withTitle: "Remove from Artifacts", action: #selector(removeArtifact), keyEquivalent: "").target = self
        }
    }

    @objc private func keepArtifact() { changeArtifact?(url, true) }
    @objc private func removeArtifact() { changeArtifact?(url, false) }

    private var showInFiles: ((URL) -> Void)?

    func addRevealInFiles(_ action: @escaping (URL) -> Void) {
        showInFiles = action
        insertItem(withTitle: "Show in Files", action: #selector(revealInFiles), keyEquivalent: "", at: items.count - 1).target = self
    }

    @objc private func revealInFiles() { showInFiles?(url) }

    private func write(_ value: String) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    // A file URL on the pasteboard lets Finder and other apps consume the file.
    @objc func copyFile() {
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    @objc private func copyName() { write(url.lastPathComponent) }
    @objc private func copyPath() { write(url.path) }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

class FileTableView: NSTableView {
    var menuForRow: ((Int) -> FileContextMenu?)?

    @objc func copy(_ sender: Any?) {
        guard selectedRow >= 0 else { return }
        menuForRow?(selectedRow)?.copyFile()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return menuForRow?(row)
    }
}
