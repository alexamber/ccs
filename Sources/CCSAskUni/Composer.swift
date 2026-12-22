import SwiftUI
import AppKit

/// Keep undo, dictation and IME behavior in the Mac text system.
struct Composer: NSViewRepresentable {
    @Binding var text: String
    var focusID: Int
    var size: CGFloat
    var submit: () -> Void
    var attach: ((Data) -> Void)? = nil

    final class Editor: NSTextView {
        var config: Composer!
        var lastFocus = -1

        override func keyDown(with event: NSEvent) {
            if !hasMarkedText() {
                switch event.keyCode {
                case 36, 76:
                    if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil) }
                    else { config.submit() }
                    return
                default: break
                }
            }
            super.keyDown(with: event)
        }

        override func paste(_ sender: Any?) {
            // Access the clipboard only when the user explicitly pastes.
            let board = NSPasteboard.general
            if let attach = config.attach, board.string(forType: .string) == nil,
               let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
                attach(data); return
            }
            pasteAsPlainText(sender)
        }

        override func didChangeText() {
            super.didChangeText()
            config.text = string
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.isVisible else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = Editor(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        editor.config = self
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: size)
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 0, height: 3)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.minSize = .zero
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        editor.config = self
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            editor.undoManager?.removeAllActions(withTarget: editor)
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        if editor.lastFocus != focusID {
            editor.lastFocus = focusID
            editor.requestFocus()
        }
    }
}
