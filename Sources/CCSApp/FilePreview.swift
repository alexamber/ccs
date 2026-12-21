import AppKit
import CCSCore

final class FilePreview: NSView {
    let closeButton = NSButton(title: "Done", target: nil, action: nil)
    private let previous = PlainButton(), next = PlainButton(), openButton = NSButton()
    private let title = NSTextField(labelWithString: "")
    private let content = ArtifactDocumentPreview()
    private let report: ReportDocumentView?
    private let files: [SessionArtifact]
    private var index: Int
    var file: SessionArtifact { files[index] }
    var onClose: (() -> Void)?
    var onOpen: ((SessionArtifact) -> Void)?

    init(files: [SessionArtifact], index: Int, interactive: Bool = false) {
        report = interactive ? ReportDocumentView() : nil
        self.files = files; self.index = index
        super.init(frame: .zero)
        wantsLayer = true
        title.font = .systemFont(ofSize: 14, weight: .semibold); title.lineBreakMode = .byTruncatingMiddle
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (button, symbol, label, action) in [(previous, "chevron.left", "Previous file", #selector(goBack)),
                                                (next, "chevron.right", "Next file", #selector(goForward))] {
            WorkspaceControls.icon(button, symbol, label)
            if !interactive { button.toolTip = label + (button === previous ? " (←)" : " (→)") }
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            button.target = self
            button.action = action
        }
        openButton.bezelStyle = .rounded; openButton.target = self; openButton.action = #selector(openFile)
        closeButton.target = self; closeButton.action = #selector(close)
        let toolbar = NSStackView(views: [previous, next, title, openButton, closeButton]); toolbar.spacing = 8
        for view in [toolbar, content] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10), content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor)])
        if let report {
            addSubview(report)
            report.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([report.topAnchor.constraint(equalTo: content.topAnchor),
                report.bottomAnchor.constraint(equalTo: content.bottomAnchor), report.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                report.trailingAnchor.constraint(equalTo: content.trailingAnchor)])
            report.onSelectArtifact = { [weak self] url in
                guard let self, let index = self.files.firstIndex(where: { $0.url.standardizedFileURL == url }) else { return false }
                self.index = index; self.displayFile(); return true
            }
        }
        displayFile()
    }
    var textReader: TextArtifactPreview? { content.reader }
    func refresh() {
        if report?.isHidden == false { report?.refreshIfChanged() }
        else { content.checkForChanges() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    private func displayFile() {
        title.stringValue = file.name; title.toolTip = file.url.path
        let html = report != nil && ["html", "htm"].contains(file.url.pathExtension.lowercased())
        report?.isHidden = !html; content.isHidden = html
        if html { content.clear(); report?.show(url: file.url) }
        else { report?.stopWatching(); content.show(file.url) }
        openButton.title = NSWorkspace.shared.urlForApplication(toOpen: file.url)
            .map { "Open in " + $0.deletingPathExtension().lastPathComponent } ?? "Open file"
        if report != nil {
            openButton.toolTip = openButton.title
            openButton.setAccessibilityLabel(openButton.title)
            openButton.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: openButton.title)
            openButton.title = ""
        }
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
