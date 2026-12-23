import AppKit
import CCSCore
import UniformTypeIdentifiers

enum DefaultFileApp {
    // Refresh metadata before opening. A file can be replaced while its menu is up.
    static func canOpen(_ url: URL) -> Bool {
        guard url.isFileURL, url.host?.isEmpty != false else { return false }
        let file = URL(fileURLWithPath: url.path, isDirectory: false)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
            .isAliasFileKey, .isExecutableKey, .volumeIsLocalKey, .contentTypeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, values.isAliasFile != true,
              values.volumeIsLocal == true, values.isExecutable == false, let type = values.contentType,
              !type.conforms(to: .executable), !type.conforms(to: .script) else { return false }
        return ArtifactIndex.types.contains(file.pathExtension.lowercased()) || type.conforms(to: .text)
            || type.conforms(to: .image) || type.conforms(to: .audiovisualContent)
    }

    static func title(for url: URL, application: (URL) -> URL? = NSWorkspace.shared.urlForApplication(toOpen:)) -> String? {
        guard canOpen(url), let app = application(url) else { return nil }
        return "Open in " + app.deletingPathExtension().lastPathComponent
    }
}

/// Capture the clicked URL when the menu opens. A search result can move or
/// disappear while the user is deciding which action to take.
final class FileContextMenu: NSMenu {
    let url: URL
    private let pasteboard: NSPasteboard
    private let opener: (URL) -> Bool

    init?(url: URL?, folder: Bool = false, including commands: NSMenu? = nil, pasteboard: NSPasteboard = .general,
          application: (URL) -> URL? = NSWorkspace.shared.urlForApplication(toOpen:),
          opener: @escaping (URL) -> Bool = NSWorkspace.shared.open) {
        guard let url, url.isFileURL else { return nil }
        self.url = url
        self.pasteboard = pasteboard
        self.opener = opener
        super.init(title: url.lastPathComponent)
        for item in commands?.items ?? [] {
            if let command = item.copy() as? NSMenuItem { addItem(command) }
        }
        if !items.isEmpty { addItem(.separator()) }
        if !folder, let title = DefaultFileApp.title(for: url, application: application) {
            addItem(withTitle: title, action: #selector(openInDefaultApp), keyEquivalent: "").target = self
            addItem(.separator())
        }
        addItem(withTitle: "Copy", action: #selector(copyFile), keyEquivalent: "").target = self
        addItem(withTitle: folder ? "Copy Folder Name" : "Copy Filename", action: #selector(copyName), keyEquivalent: "").target = self
        addItem(withTitle: "Copy Path", action: #selector(copyPath), keyEquivalent: "").target = self
        addItem(.separator())
        addItem(withTitle: "Reveal in Finder", action: #selector(reveal), keyEquivalent: "").target = self
    }

    required init(coder: NSCoder) { fatalError() }

    private var changePin: (() -> Void)?
    private var openSource: (() -> Void)?

    func addPinAction(pinned: Bool, change: @escaping (URL, Bool) -> Void) {
        changePin = { [url] in change(url, !pinned) }
        addItem(.separator())
        addItem(withTitle: pinned ? "Unpin" : "Pin", action: #selector(togglePin), keyEquivalent: "").target = self
    }

    func addOpenSource(_ action: @escaping (URL) -> Void) {
        openSource = { [url] in action(url) }
        insertItem(withTitle: "Open as Source", action: #selector(openAsSource), keyEquivalent: "", at: 0).target = self
        insertItem(.separator(), at: 1)
    }

    @objc private func togglePin() { changePin?() }
    @objc private func openAsSource() { openSource?() }
    @objc private func openInDefaultApp() {
        guard DefaultFileApp.canOpen(url), opener(url) else { NSSound.beep(); return }
    }

    private var showInFiles: ((URL) -> Void)?

    func addRevealInFiles(_ action: @escaping (URL) -> Void) {
        showInFiles = action
        insertItem(withTitle: "Show in Tree", action: #selector(revealInFiles), keyEquivalent: "", at: items.count - 1).target = self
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
