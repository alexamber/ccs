import ApplicationServices
import Foundation

/// A snapshot of the focused control only. Never read AXValue, sibling
/// controls, or the document body when a selection isn't available.
struct AccessibilitySelection: Sendable {
    var text: String?
    var googleDocument: URL?

    static func docsURL(_ raw: Any?) -> URL? {
        guard let url = raw as? URL ?? (raw as? String).flatMap(URL.init(string:)),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == "docs.google.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.path.hasPrefix("/document/") else { return nil }
        return url
    }

    private static func useful(_ value: CFTypeRef?) -> String? {
        guard let text = (value as? String) ?? (value as? NSAttributedString)?.string,
              text.unicodeScalars.contains(where: {
                  !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint && $0.value != 0xfffc
              }) else { return nil }
        return text
    }

    typealias Attribute = (AXUIElement, String, CFTypeRef?) -> CFTypeRef?

    static func read(pid: pid_t, chrome: Bool) -> Self {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.24
        // Chromium can initialize its accessibility tree lazily when the app
        // role is queried. A cold browser can take a few frames to expose focus.
        if chrome {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role)
        }
        return read(app: app, chrome: chrome) { element, key, argument in
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            var value: CFTypeRef?
            let result: AXError
            if let argument {
                result = AXUIElementCopyParameterizedAttributeValue(element, key as CFString, argument, &value)
            } else {
                var status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
                if chrome && key == "AXFocusedUIElement" {
                    for delay in [0.02, 0.045, 0.075] {
                        guard value == nil, !Task.isCancelled,
                              ProcessInfo.processInfo.systemUptime + delay < deadline else { break }
                        Thread.sleep(forTimeInterval: delay)
                        status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
                    }
                }
                result = status
            }
            if key == kAXSubroleAttribute as String,
               ![.success, .attributeUnsupported, .noValue].contains(result) {
                // Refuse to read from a control whose security state is unknown.
                return kAXSecureTextFieldSubrole as CFString
            }
            return result == .success ? value : nil
        }
    }

    static func read(app: AXUIElement, chrome: Bool, attribute: Attribute) -> Self {
        func node(_ value: CFTypeRef?) -> AXUIElement? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        guard let focus = node(attribute(app, kAXFocusedUIElementAttribute as String, nil)) else { return Self() }
        var current = focus
        var doc: URL?
        var visitedWebArea = false
        var readAncestorText = true
        // Text inside a web view, PDF or rich document can be selected on
        // its containing view rather than on the focused leaf.
        for _ in 0..<14 {
            let role = attribute(current, kAXRoleAttribute as String, nil) as? String
            guard let role, role != "AXApplication", role != "AXWindow" else { break }
            let subrole = attribute(current, kAXSubroleAttribute as String, nil) as? String
            guard subrole != kAXSecureTextFieldSubrole as String else { return Self() }
            if readAncestorText, let text = selectedText(on: current, attribute: attribute) {
                return Self(text: text)
            }
            // Never use the page behind a focused field. Docs uses an empty
            // AXTextArea in an about:blank frame, so check only its origin.
            if ["AXTextField", "AXComboBox", "AXSearchField"].contains(role) { return Self() }
            if role == "AXTextArea" { readAncestorText = false }
            if role == "AXWebArea" {
                visitedWebArea = true
                readAncestorText = false
                if chrome, let raw = attribute(current, "AXURL", nil) {
                    let url = raw as? URL ?? (raw as? String).flatMap(URL.init(string:))
                    if url?.absoluteString != "about:blank" {
                        guard let verified = docsURL(url), doc == nil || doc?.path == verified.path else { return Self() }
                        doc = verified
                    }
                }
            }
            guard let parent = node(attribute(current, kAXParentAttribute as String, nil)),
                  !CFEqual(current, parent) else { break }
            current = parent
        }
        if chrome, visitedWebArea, let window = node(attribute(app, "AXFocusedWindow", nil)),
           let document = attribute(window, "AXDocument", nil) {
            let top = docsURL(document)
            guard doc == nil || top?.path == doc?.path else { return Self() }
            doc = top
        }
        return Self(googleDocument: doc)
    }

    private static func selectedText(on current: AXUIElement, attribute: Attribute) -> String? {
        if let text = useful(attribute(current, kAXSelectedTextAttribute as String, nil)) {
            return text
        }
        if let selection = attribute(current, kAXSelectedTextRangeAttribute as String, nil),
           CFGetTypeID(selection) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(selection as! AXValue, .cfRange, &range),
               range.location >= 0, range.length > 0 {
                for key in ["AXStringForRange", "AXAttributedStringForRange"] {
                    if let text = useful(attribute(current, key, selection)) { return text }
                }
            }
        }
        if let marker = attribute(current, "AXSelectedTextMarkerRange", nil),
           let text = useful(attribute(current, "AXStringForTextMarkerRange", marker)) {
            return text
        }
        return nil
    }
}
