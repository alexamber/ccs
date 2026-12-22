import AppKit
import WebKit

/// Limit resource checks to the report's local read scope.
struct ReportAssets: Equatable {
    let addresses: [String]
    private var stamps = [URL: ArtifactStamp]()

    init(_ addresses: [String], for document: URL) {
        self.addresses = Array(addresses.prefix(32))
        let base = document.deletingLastPathComponent().standardizedFileURL
        let root = base.resolvingSymlinksInPath().path + "/"
        for address in self.addresses {
            guard let url = URL(string: address), url.isFileURL, (url.host ?? "").isEmpty else { continue }
            let file = URL(fileURLWithPath: url.path, isDirectory: false).standardizedFileURL
            guard file.path.hasPrefix(base.path + "/"), file.resolvingSymlinksInPath().path.hasPrefix(root) else { continue }
            stamps[file] = ArtifactStamp(file)
        }
    }
}

/// The host always knows which artifact is visible, including after following a report link.
final class ReportDocumentView: WKWebView, WKNavigationDelegate {
    let review = HTMLReview()
    var onSelectArtifact: ((URL) -> Bool)?
    var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private var document: URL?
    private var stamp: ArtifactStamp?
    private var loadingDocument: WKNavigation?
    private var canRetryOpen = false
    private var assets: ReportAssets?
    private var checking = false
    private var scrollPosition: CGPoint?
    private let scrollObserver = ScrollObserver()

    // WebKit retains its message handler. Keep only offsets and a navigation
    // token here, so a late scroll event cannot change a different document.
    private final class ScrollObserver: NSObject, WKScriptMessageHandler {
        var token = UUID().uuidString
        var point: CGPoint?
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any],
                  data["id"] as? String == token, let x = data["x"] as? Double, let y = data["y"] as? Double,
                  x.isFinite, y.isFinite else { return }
            point = CGPoint(x: x, y: y)
        }
    }

    var readingBookmark: TopicReadingHistory.Bookmark? {
        guard let stamp, let point = scrollPosition ?? scrollObserver.point else { return nil }
        return .init(stamp: stamp, section: 0, offset: 0, rendered: true, htmlScroll: point)
    }
    private let placeholder = NSBox()
    private let unavailable = NSTextField(wrappingLabelWithString: "This report is unavailable. It will reopen when the file returns.")

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: """
            // A script can replace its own element before the page finishes loading.
            window.reportResources = new Set();
            const observer = new MutationObserver(records => {
                for (const record of records) {
                    for (const node of record.addedNodes) {
                        if (node.nodeName !== 'SCRIPT') continue;
                        const path = node.src;
                        if (path?.startsWith('file:') && path.length <= 4096) window.reportResources.add(path);
                        if (window.reportResources.size >= 32) { observer.disconnect(); return; }
                    }
                }
            });
            observer.observe(document, {childList: true, subtree: true});
            addEventListener('load', () => observer.disconnect(), {once: true});
            for (const event of ['pointerdown', 'keydown', 'wheel', 'input']) {
                addEventListener(event, e => {
                    if (e.isTrusted) window.lastInteraction = performance.now();
                }, {capture: true, passive: true});
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        super.init(frame: .zero, configuration: configuration)
        configuration.userContentController.add(scrollObserver, contentWorld: .defaultClient, name: "reportScroll")
        navigationDelegate = self
        review.install(in: self)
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

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        if review.canBegin { review.button.addToMenu(menu) }
    }

    func show(url: URL, restoring bookmark: TopicReadingHistory.Bookmark? = nil) {
        stopWatching()
        review.reset(file: url)
        document = url.standardizedFileURL
        stamp = ArtifactStamp(url)
        if let bookmark, bookmark.stamp == stamp, let point = bookmark.htmlScroll,
           point.x.isFinite, point.y.isFinite { scrollPosition = point }
        canRetryOpen = stamp != nil
        placeholder.isHidden = stamp != nil
        unavailable.stringValue = "This report is unavailable. It will reopen when the file returns."
        if stamp != nil { loadingDocument = loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { loadHTMLString("", baseURL: nil) }
    }

    func refreshIfChanged() {
        guard let document else { return }
        let current = ArtifactStamp(document)
        if current != stamp && (current == nil || !placeholder.isHidden || url?.standardizedFileURL.path != document.path) {
            show(url: document)
            return
        }
        guard !checking, let navigation = loadingDocument, let current, !inLiveResize,
              NSEvent.pressedMouseButtons == 0, window?.attachedSheet == nil else { return }
        if current != stamp {
            checking = true
            reloadWhenIdle(current, navigation)
        } else if let assets {
            checking = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let latest = ReportAssets(assets.addresses, for: document)
                DispatchQueue.main.async {
                    guard let self, self.loadingDocument === navigation else { return }
                    if assets != latest { self.reloadWhenIdle(current, navigation) }
                    else { self.checking = false }
                }
            }
        }
    }

    private func reloadWhenIdle(_ current: ArtifactStamp, _ navigation: WKNavigation) {
        evaluateJavaScript("""
            (performance.now() - window.lastInteraction < 750 || !getSelection()?.isCollapsed ||
             document.activeElement?.isContentEditable || document.activeElement?.matches('input, textarea, select'))
             ? null : [scrollX, scrollY]
            """, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.loadingDocument === navigation else { return }
            self.checking = false
            guard case .success(let value) = result, let offsets = value as? [NSNumber], offsets.count == 2,
                  let document = self.document, ArtifactStamp(document) == current else { return }
            self.scrollPosition = CGPoint(x: offsets[0].doubleValue, y: offsets[1].doubleValue)
            self.assets = nil
            self.stamp = current
            self.loadingDocument = self.reloadFromOrigin()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === loadingDocument, let document else { return }
        scrollObserver.token = UUID().uuidString
        scrollObserver.point = scrollPosition
        let restore = scrollPosition.map { "window.scrollTo({left: \($0.x), top: \($0.y), behavior: 'instant'})" } ?? ""
        evaluateJavaScript("""
            (() => {
                if (window.lastInteraction == null) { \(restore) }
                const report = () => window.webkit.messageHandlers.reportScroll.postMessage({
                    id: '\(scrollObserver.token)', x: scrollX, y: scrollY
                });
                addEventListener('scroll', report, {passive: true});
                report();
            })()
            """, in: nil, in: .defaultClient)
        scrollPosition = nil
        review.loaded()
        // Inspect the DOM once after load. The periodic refresh only compares file metadata.
        evaluateJavaScript("""
            (() => {
                const paths = window.reportResources || new Set();
                for (const item of document.querySelectorAll('script[src], link[rel~=stylesheet][href], img[src]')) {
                    const path = item.currentSrc || item.src || item.href;
                    if (path?.startsWith('file:') && path.length <= 4096) paths.add(path);
                    if (paths.size >= 32) break;
                }
                return [...paths].slice(0, 32);
            })()
            """, in: nil, in: .defaultClient) { [weak self] result in
            guard case .success(let value) = result, let paths = value as? [String], !paths.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async {
                let snapshot = ReportAssets(paths, for: document)
                DispatchQueue.main.async {
                    guard let self, self.loadingDocument === navigation else { return }
                    self.assets = snapshot
                }
            }
        }
    }

    func stopWatching() {
        review.reset(file: nil)
        scrollObserver.token = UUID().uuidString
        scrollObserver.point = nil
        assets = nil; checking = false; scrollPosition = nil
        document = nil; stamp = nil; loadingDocument = nil; stopLoading()
    }

    private func loadFailed(_ navigation: WKNavigation?, error: Error) {
        guard let navigation, navigation === loadingDocument, (error as NSError).code != NSURLErrorCancelled else { return }
        // A rapid switch can supersede WebKit's first local read grant. Reissue it
        // once for the same regular file, without widening the allowed directory.
        if canRetryOpen, (error as NSError).domain == NSURLErrorDomain,
           (error as NSError).code == NSURLErrorCannotOpenFile,
           let document, let stamp, ArtifactStamp(document) == stamp {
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
