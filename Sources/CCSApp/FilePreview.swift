import AppKit
import Quartz
import CCSCore

final class FilePreview: NSView {
    let closeButton = NSButton(title: "Done", target: nil, action: nil)
    private let previous = NSButton(), next = NSButton(), openButton = NSButton()
    private let title = NSTextField(labelWithString: "")
    private let content = QLPreviewView(frame: .zero, style: .normal)!
    private let files: [SessionArtifact]
    private var index: Int
    var file: SessionArtifact { files[index] }
    var onClose: (() -> Void)?
    var onOpen: ((SessionArtifact) -> Void)?

    init(files: [SessionArtifact], index: Int) {
        self.files = files; self.index = index
        super.init(frame: .zero)
        wantsLayer = true
        title.font = .systemFont(ofSize: 14, weight: .semibold); title.lineBreakMode = .byTruncatingMiddle
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (button, symbol, label, action) in [(previous, "chevron.left", "Previous file", #selector(goBack)),
                                                (next, "chevron.right", "Next file", #selector(goForward))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.title = ""; button.bezelStyle = .rounded; button.toolTip = label; button.target = self; button.action = action
        }
        openButton.bezelStyle = .rounded; openButton.target = self; openButton.action = #selector(openFile)
        closeButton.target = self; closeButton.action = #selector(close)
        let toolbar = NSStackView(views: [previous, next, title, openButton, closeButton]); toolbar.spacing = 8
        content.autostarts = false
        for view in [toolbar, content] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10), content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor)])
        displayFile()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    private func displayFile() {
        title.stringValue = file.name; title.toolTip = file.url.path
        content.previewItem = file.url as NSURL
        openButton.title = NSWorkspace.shared.urlForApplication(toOpen: file.url)
            .map { "Open in " + $0.deletingPathExtension().lastPathComponent } ?? "Open file"
        previous.isEnabled = index > 0; next.isEnabled = index + 1 < files.count
    }
    func move(_ step: Int) {
        guard files.indices.contains(index + step) else { return }
        index += step; displayFile()
    }
    @objc private func goBack() { move(-1) }
    @objc private func goForward() { move(1) }
    @objc private func openFile() { onOpen?(file) }
    @objc private func close() { onClose?() }
}
