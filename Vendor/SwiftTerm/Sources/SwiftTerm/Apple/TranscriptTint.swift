import AppKit

/// Presentation only. Read cells after SwiftTerm has interpreted the terminal protocol.
public enum TerminalTranscriptRole: Sendable {
    case prompt, assistant, tool, approval, completed

    public static func classify(_ text: String) -> Self? {
        let line = text.drop(while: { $0 == " " })
        switch line.first {
        case "›", "❯": return .prompt
        case "✔", "✓": return .approval
        case "▸", "▶", "⎿": return .tool
        case "•", "●":
            let body = line.dropFirst().drop(while: { $0 == " " })
            guard !body.isEmpty else { return nil }
            if body.hasPrefix("Used computer ·") || body.hasPrefix("Using computer ·") ||
                body.contains("• esc to interrupt") { return .tool }
            if body.hasPrefix("Worked for ") { return .completed }
            let verb = body.prefix(while: { $0.isLetter })
            switch verb {
            case "Completed", "Finished": return .completed
            case "Interacted", "Ran", "Running", "Explored", "Called", "Edited", "Searched", "Read", "Wrote": return .tool
            default: return .assistant
            }
        default: return nil
        }
    }

    public static func isDark(_ background: NSColor) -> Bool {
        guard let rgb = background.usingColorSpace(.sRGB) else { return true }
        return ColorContrast.relativeLuminance(.init(red: rgb.redComponent, green: rgb.greenComponent,
                                                    blue: rgb.blueComponent)) < 0.18
    }

    public func color(dark: Bool) -> NSColor {
        let rgb: UInt32
        switch self {
        case .prompt: rgb = dark ? 0x8ac5ff : 0x074f97
        case .assistant: rgb = dark ? 0xddb9ff : 0x693395
        case .tool: rgb = dark ? 0xffc478 : 0x8c4a06
        case .approval: rgb = dark ? 0x87edab : 0x066237
        case .completed: rgb = dark ? 0x78e4e6 : 0x005965
        }
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    public static func accepts(_ attr: Attribute) -> Bool {
        guard attr.style.intersection([.inverse, .invisible, .underline, .blink]).isEmpty,
              attr.underlineStyle == .none else { return false }
        func neutral(_ color: Attribute.Color) -> Bool {
            switch color {
            case .defaultColor, .defaultInvertedColor: return true
            case .ansi256(let code): return [0, 7, 8, 15].contains(code) || code >= 232
            case .trueColor(let r, let g, let b): return max(r, g, b) - min(r, g, b) <= 8
            }
        }
        return neutral(attr.fg) && neutral(attr.bg)
    }
}

/// Cached with the row, never stored in the PTY or its copied cells.
struct TranscriptTint: Equatable {
    let role: TerminalTranscriptRole
    let markerOnly: Int?

    func applies(at column: Int) -> Bool {
        markerOnly == nil || column == markerOnly
    }

    var continuation: Self? { role == .assistant ? nil : self }

    static func classify(_ line: BufferLine, columns: Int) -> Self? {
        let limit = min(line.count, columns)
        for column in 0..<limit {
            let cell = line.packedView(at: column)
            if cell.code == 0 || cell.code == 32 { continue }
            // All role markers are non-ASCII. Only bullets need the rest of the line.
            if cell.isSimpleRune && cell.code < 128 { return nil }
            let marker = cell.getText()
            let text = marker == "•" || marker == "●"
                ? line.translateToString(trimRight: true, startCol: column, endCol: limit)
                : marker
            guard let role = TerminalTranscriptRole.classify(text) else { return nil }
            if role == .assistant {
                let body = text.dropFirst().drop(while: { $0 == " " })
                if !body.hasPrefix("I ") && !body.hasPrefix("I’") && !body.hasPrefix("I'") && !body.hasPrefix("We ") {
                    return Self(role: role, markerOnly: column)
                }
            }
            return Self(role: role, markerOnly: nil)
        }
        return nil
    }
}
