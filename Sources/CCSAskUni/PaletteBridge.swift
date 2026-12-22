import AppKit
import CCSCore

package struct SelectionResult {
    package let text: String?
    package let docs: GoogleDocsTarget?

    package init(text: String? = nil, docs: GoogleDocsTarget? = nil) {
        self.text = text
        self.docs = docs
    }
}

extension UniController {
    public var askShortcutAvailable: Bool {
        get { model.askShortcutAvailable }
        set { model.askShortcutAvailable = newValue }
    }
    public var expandQuickAsks: Bool { model.preferences.showQuickInCCS }
    public var showingPermissions: Bool { model.showingAccess }
    public func canAttach(to id: UUID) -> Bool { model.canAttach(to: id) }

    /// Take the selection before the panel becomes key. Never substitute clipboard contents.
    public static func selectedText() async -> String? { await Capture.selection().text }
    package static func menuSelection(from source: NSRunningApplication) async -> SelectionResult {
        await Capture.selection(menuSource: source)
    }

    public func endPresentation() { model.endPresentation() }
    public func expireQuickAsks() { model.expire() }
}
