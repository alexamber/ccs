import AppKit

enum MarkdownArtifact {
    static func supports(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }

    /// Keep a single TextKit block per Markdown block, including across inline emphasis and links.
    static func render(_ source: String, base: URL?) throws -> NSAttributedString {
        let parsed = try AttributedString(markdown: source, baseURL: base)
        let result = NSMutableAttributedString()
        var lastBlock: Int?, lastListItem: Int?
        let widths = columnWidths(in: parsed)
        var tables = [Int: NSTextTable]()
        var paragraph = NSMutableParagraphStyle()
        var heading: Int?, codeBlock = false, quote = false, tableHeader = false
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity
            let inline = run.inlinePresentationIntent ?? []
            if result.length == 0 || block != lastBlock {
                if result.length > 0 {
                    result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
                }
                heading = nil; codeBlock = false; quote = false; tableHeader = false
                paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 3
                paragraph.paragraphSpacing = 9
                var ordinal: Int?, itemID: Int?, row = 0, col = 0, depth = 0, ordered = false
                for component in components {
                    switch component.kind {
                    case .header(let level):
                        heading = level
                        paragraph.paragraphSpacingBefore = result.length == 0 ? 0 : 9
                        paragraph.paragraphSpacing = 6
                    case .codeBlock: codeBlock = true
                    case .blockQuote: quote = true
                    case .listItem(let index) where ordinal == nil: ordinal = index; itemID = component.identity
                    case .orderedList:
                        if depth == 0 { ordered = true }
                        depth += 1
                    case .unorderedList: depth += 1
                    case .tableHeaderRow: tableHeader = true
                    case .tableRow(let index): row = index
                    case .tableCell(let index): col = index
                    case .table(let columns):
                        guard columns.indices.contains(col) else { continue }
                        let table = tables[component.identity] ?? NSTextTable()
                        table.numberOfColumns = columns.count
                        table.layoutAlgorithm = .fixedLayoutAlgorithm
                        table.collapsesBorders = true
                        table.setContentWidth(100, type: .percentage)
                        table.setWidth(8, type: .absolute, for: .margin, edge: .maxY)
                        tables[component.identity] = table
                        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
                        if let proportions = widths[component.identity] {
                            cell.setContentWidth(proportions[col], type: .percentage)
                        }
                        cell.setWidth(5, type: .absolute, for: .padding)
                        cell.setWidth(0.5, type: .absolute, for: .border)
                        cell.setBorderColor(.separatorColor)
                        if tableHeader { cell.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07) }
                        paragraph.textBlocks = [cell]
                        paragraph.paragraphSpacing = 0
                        switch columns[col].alignment {
                        case .right: paragraph.alignment = .right
                        case .center: paragraph.alignment = .center
                        default: break
                        }
                    default: break
                    }
                }
                if depth > 0 {
                    paragraph.firstLineHeadIndent = CGFloat(depth - 1) * 17 + 3
                    paragraph.headIndent = paragraph.firstLineHeadIndent + 17
                    paragraph.paragraphSpacing = 5
                }
                if codeBlock || quote {
                    let box = NSTextBlock()
                    box.setContentWidth(100, type: .percentage)
                    box.setWidth(10, type: .absolute, for: .padding)
                    if codeBlock {
                        box.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055)
                        paragraph.paragraphSpacing = 0
                    } else {
                        box.setWidth(3, type: .absolute, for: .border, edge: .minX)
                        box.setBorderColor(.separatorColor)
                    }
                    paragraph.textBlocks.insert(box, at: 0)
                }
                if let ordinal, lastListItem != itemID {
                    result.append(NSAttributedString(string: ordered ? "\(ordinal). " : "• ", attributes: [
                        .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]))
                }
                lastListItem = itemID
            }

            let monospace = codeBlock || inline.contains(.code)
            let size: CGFloat = heading.map { [29, 22, 18, 16, 15, 15][min(6, max(1, $0)) - 1] } ?? (monospace ? 13 : 15)
            let weight: NSFont.Weight = heading != nil || tableHeader || inline.contains(.stronglyEmphasized) ? .semibold : .regular
            var font = monospace ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
            if inline.contains(.emphasized), let italic = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: font.pointSize) { font = italic }
            var style: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph, .foregroundColor: quote ? NSColor.secondaryLabelColor : NSColor.labelColor]
            if inline.contains(.code) {
                style[.foregroundColor] = NSColor.systemIndigo
                style[.backgroundColor] = NSColor.systemIndigo.withAlphaComponent(0.09)
            }
            if inline.contains(.strikethrough) { style[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, (base != nil && link.isFileURL) || ["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                style[.link] = link
                style[.foregroundColor] = NSColor.linkColor
            }
            var text = String(parsed.characters[run.range])
            if inline.contains(.softBreak) { text = " " }
            // The parser adds a terminal newline to fenced code. Block separation supplies it here.
            if codeBlock && text.hasSuffix("\n") { text.removeLast() }
            let segment = NSMutableAttributedString(string: text, attributes: style)
            if codeBlock { colorCode(segment) }
            result.append(segment)
            lastBlock = block
        }
        // TextKit terminates a table cell with a paragraph break, including the final cell.
        if paragraph.textBlocks.last is NSTextTableBlock {
            result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph]))
        }
        return result
    }

    /// Leave room for prose columns without letting a single long value dominate a narrow pane.
    private static func columnWidths(in parsed: AttributedString) -> [Int: [CGFloat]] {
        var lengths = [Int: [Int]]()
        var cellID: Int?, count = 0
        for run in parsed.runs {
            guard let components = run.presentationIntent?.components,
                  let cell = components.first, case .tableCell(let col) = cell.kind,
                  let owner = components.first(where: { if case .table = $0.kind { return true }; return false }),
                  case .table(let columns) = owner.kind, columns.indices.contains(col) else { continue }
            if cell.identity != cellID { count = 0; cellID = cell.identity }
            count += parsed.characters[run.range].prefix(96).count
            let previous = lengths[owner.identity]?[col] ?? 5
            lengths[owner.identity, default: Array(repeating: 5, count: columns.count)][col] = max(previous, min(96, count))
        }
        return lengths.mapValues { counts in
            let weights = counts.map { CGFloat(cbrt(Double($0))) }
            let sum = weights.reduce(0, +)
            return weights.map { 100 * $0 / sum }
        }
    }

    // One lexical pass so strings and comments retain their color even when they contain keywords.
    private static let tokens = try! NSRegularExpression(pattern: #"(?m)(//[^\n]*|^[ \t]*#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|\b(let|var|func|def|class|struct|return|if|else|guard|for|in|import|from|const|function|await|async|try|throw|true|false|null|nil)\b|\b\d+(?:\.\d+)?\b"#)

    private static func colorCode(_ segment: NSMutableAttributedString) {
        tokens.enumerateMatches(in: segment.string, range: NSRange(location: 0, length: segment.length)) { match, _, _ in
            guard let match else { return }
            let color: NSColor
            if match.range(at: 1).location != NSNotFound { color = .secondaryLabelColor }
            else if match.range(at: 2).location != NSNotFound { color = .systemBrown }
            else if match.range(at: 3).location != NSNotFound { color = .systemPurple }
            else { color = .systemBlue }
            segment.addAttribute(.foregroundColor, value: color, range: match.range)
        }
    }
}
