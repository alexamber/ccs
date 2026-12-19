import AppKit
import WebKit

/// The host always knows which artifact is visible, including after following a report link.
final class ReportDocumentView: WKWebView, WKNavigationDelegate {
    var onSelectArtifact: ((URL) -> Bool)?
    var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private var document: URL?
    private var stamp: Stamp?
    private var loadingDocument: WKNavigation?
    private var canRetryOpen = false
    private let placeholder = NSBox()
    private let unavailable = NSTextField(wrappingLabelWithString: "This report is unavailable. It will reopen when the file returns.")

    private struct Stamp: Equatable {
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let seconds: Int
        let nanos: Int
        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = info.st_ino; mode = info.st_mode; size = info.st_size
            seconds = info.st_mtimespec.tv_sec; nanos = info.st_mtimespec.tv_nsec
        }
    }

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        placeholder.boxType = .custom; placeholder.borderWidth = 0; placeholder.fillColor = .windowBackgroundColor
        placeholder.titlePosition = .noTitle; placeholder.isHidden = true
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        unavailable.alignment = .center; unavailable.textColor = .secondaryLabelColor
        unavailable.translatesAutoresizingMaskIntoConstraints = false
        placeholder.contentView?.addSubview(unavailable)
        let messageWidth = unavailable.widthAnchor.constraint(lessThanOrEqualTo: placeholder.widthAnchor, constant: -32)
        messageWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([placeholder.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor), placeholder.topAnchor.constraint(equalTo: topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: bottomAnchor), unavailable.centerXAnchor.constraint(equalTo: placeholder.centerXAnchor),
            unavailable.centerYAnchor.constraint(equalTo: placeholder.centerYAnchor),
            messageWidth])
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func show(url: URL) {
        loadingDocument = nil
        stopLoading()
        document = url.standardizedFileURL
        stamp = Stamp(url)
        canRetryOpen = stamp != nil
        placeholder.isHidden = stamp != nil
        unavailable.stringValue = "This report is unavailable. It will reopen when the file returns."
        if stamp != nil { loadingDocument = loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { loadHTMLString("", baseURL: nil) }
    }

    func refreshIfChanged() {
        guard let document else { return }
        let current = Stamp(document)
        guard current != stamp else { return }
        if current == nil || !placeholder.isHidden || url?.standardizedFileURL.path != document.path {
            show(url: document)
        } else {
            stamp = current
            loadingDocument = reloadFromOrigin()
        }
    }

    func stopWatching() {
        document = nil; stamp = nil; loadingDocument = nil; stopLoading()
    }

    private func loadFailed(_ navigation: WKNavigation?, error: Error) {
        guard let navigation, navigation === loadingDocument, (error as NSError).code != NSURLErrorCancelled else { return }
        // A rapid switch can supersede WebKit's first local read grant. Reissue it
        // once for the same regular file, without widening the allowed directory.
        if canRetryOpen, (error as NSError).domain == NSURLErrorDomain,
           (error as NSError).code == NSURLErrorCannotOpenFile,
           let document, let stamp, Stamp(document) == stamp {
            canRetryOpen = false
            loadingDocument = loadFileURL(document, allowingReadAccessTo: document.deletingLastPathComponent())
            return
        }
        unavailable.stringValue = error.localizedDescription
        placeholder.isHidden = false
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(navigation, error: error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let document, window?.isVisible == true { show(url: document) }
        else { stamp = nil }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { decisionHandler(.cancel); return }
        if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        if target.absoluteString == "about:blank" && stamp == nil { decisionHandler(.allow); return }
        guard let document else { decisionHandler(.cancel); return }
        if action.targetFrame != nil, target.isFileURL,
           target.standardizedFileURL.path == document.path {
            decisionHandler(.allow); return
        }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated, action.sourceFrame.isMainFrame else { return }
        if target.isFileURL {
            _ = onSelectArtifact?(target.standardizedFileURL)
        } else if ["https", "http"].contains(target.scheme?.lowercased()) {
            openExternal(target)
        }
    }
}
