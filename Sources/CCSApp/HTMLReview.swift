import AppKit
import WebKit

/// Only the isolated main-frame script can report geometry. A native action
/// reads the selected text and the host supplies the document and session.
final class HTMLReview: NSObject, WKScriptMessageHandler {
    let button = SelectionCommentButton()
    var canComment: (() -> Bool)?
    var onComment: ((ReviewSelection, NSView) -> Void)?
    private weak var web: WKWebView?
    private var file: URL?
    private var pending: ReviewSelection?
    private var selectionRect: CGRect?
    private var revision = 0

    func install(in web: WKWebView) {
        self.web = web
        button.target = self
        button.action = #selector(begin)
        let controller = web.configuration.userContentController
        controller.add(self, contentWorld: .defaultClient, name: "selectionBounds")
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd,
                                               forMainFrameOnly: true, in: .defaultClient))
    }

    func reset(file: URL?) {
        revision += 1
        self.file = file
        button.removeFromSuperview()
        pending = nil
        selectionRect = nil
        button.isHidden = true
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let web, message.webView === web, let file,
              message.frameInfo.request.url?.standardizedFileURL.path == file.standardizedFileURL.path else { return }
        selectionRect = nil
        if let values = message.body as? [NSNumber], values.count == 5, values[4].doubleValue > 0 {
            let scale = web.bounds.width / values[4].doubleValue
            let x = values[0].doubleValue * scale, top = values[1].doubleValue * scale
            let height = values[3].doubleValue * scale
            selectionRect = CGRect(x: x, y: web.isFlipped ? top : web.bounds.height - top - height,
                                   width: values[2].doubleValue * scale, height: height)
        }
        updateButton()
    }

    func updateButton() {
        guard let web, let host = web.superview, let rect = selectionRect, rect.intersects(web.bounds), canComment?() == true,
              onComment != nil else { button.isHidden = true; return }
        let size = button.frame.size
        let box = web.bounds.insetBy(dx: 6, dy: 4)
        guard box.width >= size.width, box.height >= size.height else { button.isHidden = true; return }
        var x = rect.maxX + 8, y = rect.midY - size.height / 2
        if x + size.width > box.maxX {
            x = rect.maxX - size.width
            y = rect.minY - size.height - 4
            if y < box.minY { y = rect.maxY + 4 }
        }
        x = max(box.minX, min(x, box.maxX - size.width))
        y = max(box.minY, min(y, box.maxY - size.height))
        // The WebKit compositor can cover AppKit children. Place the control
        // in the document pane above the web view, in its own coordinates.
        if button.superview !== host { host.addSubview(button, positioned: .above, relativeTo: web) }
        let target = CGRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
        button.frame = web.convert(target, to: host)
        button.isHidden = false
    }

    var canBegin: Bool {
        guard !button.isHidden, let web, let focus = web.window?.firstResponder as? NSView else { return false }
        return focus === web || focus.isDescendant(of: web)
    }

    @objc func begin() {
        guard let file, let web, !button.isHidden, canComment?() == true else { return }
        let request = revision
        web.evaluateJavaScript("window.reviewSelection()", in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.revision == request, self.canComment?() == true, !self.button.isHidden,
                  case .success(let value) = result, let data = value as? [String: Any],
                  let excerpt = data["excerpt"] as? String, !excerpt.isEmpty,
                  let start = data["start"] as? [Int], let end = data["end"] as? [Int] else { return }
            self.onComment?(.init(url: file, location: "Rendered HTML", excerpt: excerpt,
                                  htmlRange: .init(start: start, end: end)), self.button)
        }
    }

    func finish() {
        selectionRect = nil
        button.isHidden = true
        web?.evaluateJavaScript("getSelection()?.removeAllRanges()", in: nil, in: .defaultClient)
    }

    func navigate(to note: ReviewSelection) {
        guard let web, let range = note.htmlRange, note.url == file else { return }
        if web.isLoading { pending = note; return }
        web.window?.makeFirstResponder(web)
        web.callAsyncJavaScript("""
            const restore = path => path.slice(0,-1).reduce((node,i) => node?.childNodes[i], document.body);
            const selection = getSelection();
            try {
                const r = new Range();
                r.setStart(restore(start), start.at(-1));
                r.setEnd(restore(end), end.at(-1));
                selection.removeAllRanges();
                selection.addRange(r);
                if (selection.toString() === excerpt) {
                    const el = r.startContainer;
                    (el.parentElement || el).scrollIntoView({block: 'center'});
                    return true;
                }
                selection.removeAllRanges();
            } catch {}
            return window.find(excerpt, true, false, true);
            """, arguments: ["start": range.start, "end": range.end, "excerpt": note.excerpt],
             in: nil, in: .defaultClient)
    }

    func loaded() {
        guard let pending else { return }
        self.pending = nil
        navigate(to: pending)
    }

    private static let script = """
        (() => {
            const selection = () => {
                const s = getSelection();
                if (!s?.rangeCount || s.isCollapsed || !document.body?.contains(s.anchorNode) ||
                    !document.body.contains(s.focusNode) ||
                    document.activeElement?.matches('input,textarea,select') ||
                    document.activeElement?.isContentEditable) return null;
                return s;
            };
            window.reviewSelection = () => {
                const s = selection();
                if (!s) return null;
                const r = s.getRangeAt(0);
                const path = (node, offset) => {
                    const indices = [offset];
                    while (node !== document.body) {
                        indices.push(Array.prototype.indexOf.call(node.parentNode.childNodes, node));
                        node = node.parentNode;
                    }
                    return indices.reverse();
                };
                return {excerpt: s.toString(), start: path(r.startContainer, r.startOffset),
                        end: path(r.endContainer, r.endOffset)};
            };
            let scheduled = false, shown = false, dragging = false;
            const update = () => {
                if (scheduled) return;
                scheduled = true;
                // WebKit can pause display frames when an AppKit sheet or
                // another window covers the preview.
                setTimeout(() => {
                    scheduled = false;
                    const s = !dragging && selection();
                    const rects = s && s.getRangeAt(0).getClientRects();
                    let rect = null;
                    if (rects) {
                        for (let i = rects.length - 1; i >= 0; --i) {
                            const r = rects[i];
                            if (r.bottom < 0) break;
                            if (r.width && r.top < innerHeight && r.left < innerWidth && r.right > 0) {
                                rect = [r.left, r.top, r.width, r.height, innerWidth];
                                break;
                            }
                        }
                    }
                    if (rect || shown) webkit.messageHandlers.selectionBounds.postMessage(rect || []);
                    shown = !!rect;
                }, 16);
            };
            document.addEventListener('selectionchange', update);
            addEventListener('pointerdown', () => { dragging = true; update(); }, true);
            for (const event of ['pointerup', 'pointercancel', 'blur']) {
                addEventListener(event, () => { dragging = false; update(); }, true);
            }
            for (const event of ['scroll', 'resize']) {
                addEventListener(event, () => { if (!getSelection()?.isCollapsed) update(); },
                                 {capture:true, passive:true});
            }
        })();
        """
}
