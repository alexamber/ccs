import AppKit

enum ArtifactTextStyle {
    static let extensions: Set<String> = SourceHighlight.extensions.union(["txt", "md", "markdown", "csv", "tsv", "log", "json", "jsonl", "yaml", "yml", "toml", "ini", "conf", "env", "properties", "gradle", "lua", "r"])

    private struct Rule {
        let pattern: NSRegularExpression
        let attributes: [NSAttributedString.Key: Any]

        init(_ pattern: String, _ attributes: [NSAttributedString.Key: Any]) {
            self.pattern = try! NSRegularExpression(pattern: pattern)
            self.attributes = attributes
        }
    }

    private static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let bold = NSFont.systemFont(ofSize: 14, weight: .bold)
    private static let markdown = [
        Rule(#"(?m)^ {0,3}#{1,6}[ \t]+[^\r\n]*"#, [.font: NSFont.systemFont(ofSize: 17, weight: .semibold)]),
        Rule(#"(?m)^ {0,3}>[^\r\n]*"#, [.foregroundColor: NSColor.secondaryLabelColor]),
        Rule(#"\*\*[^*\r\n]+\*\*"#, [.font: bold]),
        Rule(#"\[[^\[\]\r\n]+\]\([^\s()]+\)"#, [.foregroundColor: NSColor.linkColor]),
        Rule(#"\x60[^\x60\r\n]+\x60"#, [.font: mono, .foregroundColor: NSColor.systemPurple]),
        Rule(#"(?ms)^ {0,3}\x60{3}[^\r\n]*\n.*?(?:^ {0,3}\x60{3}[^\r\n]*$|\z)"#,
             [.font: mono, .foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.10)])
    ]
    private static let structured = [
        Rule(#"(?m)^[ \t-]*[A-Za-z_][\w.-]*[ \t]*:"#, [.foregroundColor: NSColor.systemBlue]),
        Rule(#"\b(?:true|false|null)\b"#, [.foregroundColor: NSColor.systemPurple]),
        Rule(#""(?:\\.|[^"\\\r\n])*"[ \t]*:"#, [.foregroundColor: NSColor.systemBlue])
    ]
    private static let plain = [
        Rule(#"(?i)\b(?:error|fatal|failed)\b"#, [.foregroundColor: NSColor.systemRed]),
        Rule(#"(?i)\b(?:warn|warning|todo|fixme)\b"#, [.foregroundColor: NSColor.systemOrange])
    ]

    static func render(_ text: String, extension ext: String) -> NSAttributedString {
        let isMarkdown = ext == "md" || ext == "markdown"
        let styled = NSMutableAttributedString(string: text, attributes: [
            .font: isMarkdown ? NSFont.systemFont(ofSize: 14) : mono, .foregroundColor: NSColor.labelColor
        ])
        if SourceHighlight.extensions.contains(ext) {
            SourceHighlight.apply(to: styled, extension: ext)
            return styled
        }
        let rules: [Rule]
        if isMarkdown { rules = markdown }
        else if ["json", "jsonl", "yaml", "yml"].contains(ext) { rules = structured }
        else if ext == "txt" || ext == "log" { rules = plain }
        else { rules = [] }
        let range = NSRange(location: 0, length: styled.length)
        for rule in rules {
            rule.pattern.enumerateMatches(in: text, range: range) { match, _, _ in
                if let match { styled.addAttributes(rule.attributes, range: match.range) }
            }
        }
        return styled
    }
}
