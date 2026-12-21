import AppKit
import Quartz
import PDFKit
import CCSCore

/// The picker and workspace share the bounded reader and system document preview.
final class ArtifactDocumentPreview: NSView {
    static let supportedExtensions = ArtifactIndex.types.union(ArtifactTextStyle.extensions)
    var onLocalLink: ((URL) -> Bool)?
    var onMarker: ((Int) -> Void)?
    var canComment: (() -> Bool)?
    var onComment: ((ReviewSelection, NSView) -> Void)?
    var onHTMLPreview: (() -> Void)?
    var reader: TextArtifactPreview? { subviews.first as? TextArtifactPreview }

    private var zoom: CGFloat = 1
    private var file: URL?
    private var stamp: ArtifactStamp?
    private weak var scrolling: NSScrollView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        for event in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged), name: event, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func scrollChanged(_ notification: Notification) {
        guard let scroll = notification.object as? NSScrollView, scroll.isDescendant(of: self) else { return }
        scrolling = notification.name == NSScrollView.willStartLiveScrollNotification ? scroll : nil
    }

    fileprivate var canRefresh: Bool {
        scrolling == nil && window?.attachedSheet == nil && !inLiveResize && NSEvent.pressedMouseButtons == 0
    }

    func checkForChanges() {
        if let reader { reader.checkForChanges(); return }
        guard let file, canRefresh, let current = ArtifactStamp(file), current != stamp else { return }
        if let pdf = subviews.first as? PDFView {
            guard pdf.currentSelection?.string?.isEmpty != false, let updated = PDFDocument(url: file),
                  updated.pageCount > 0 else { return }
            let destination = pdf.currentDestination
            let index = destination?.page.flatMap { pdf.document?.index(for: $0) } ?? 0
            let auto = pdf.autoScales, scale = pdf.scaleFactor
            pdf.document = updated
            pdf.autoScales = auto
            if !auto { pdf.scaleFactor = scale }
            if let destination, let page = updated.page(at: min(index, updated.pageCount - 1)) {
                pdf.go(to: PDFDestination(page: page, at: destination.point))
            }
        } else if let scroll = subviews.first as? NSScrollView, let preview = scroll.documentView as? QLPreviewView {
            preview.refreshPreviewItem()
        }
        stamp = current
    }

    func setZoom(_ factor: CGFloat) {
        zoom = factor
        if let reader { reader.setZoom(factor) }
        else if let pdf = subviews.first as? PDFView {
            pdf.autoScales = factor == 1
            if !pdf.autoScales { pdf.scaleFactor = pdf.scaleFactorForSizeToFit * factor }
        } else if let scroll = subviews.first as? NSScrollView { scroll.magnification = factor }
    }

    func show(_ url: URL, asText: Bool = false, restoring bookmark: TopicReadingHistory.Bookmark? = nil) {
        clear()
        file = url
        stamp = ArtifactStamp(url)
        let view: NSView
        if asText || ArtifactTextStyle.extensions.contains(url.pathExtension.lowercased()) {
            let text = TextArtifactPreview()
            if asText && ["html", "htm"].contains(url.pathExtension.lowercased()) {
                text.onHTMLPreview = onHTMLPreview
            }
            text.onLocalLink = onLocalLink
            text.onComment = onComment
            text.canComment = canComment
            text.onMarker = onMarker
            view = text
            text.show(url, restoring: bookmark)
        } else if url.pathExtension.lowercased() == "pdf", let document = PDFDocument(url: url) {
            let pdf = PDFView(frame: bounds)
            pdf.document = document
            pdf.autoScales = true
            view = pdf
        } else {
            guard let preview = QLPreviewView(frame: bounds, style: .normal) else { return }
            preview.autostarts = false
            preview.previewItem = url as NSURL
            let scroll = NSScrollView(frame: bounds)
            scroll.allowsMagnification = true
            scroll.minMagnification = 0.5
            scroll.maxMagnification = 3
            scroll.documentView = preview
            preview.autoresizingMask = [.width, .height]
            view = scroll
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        setZoom(zoom)
    }

    func clear() {
        file = nil; stamp = nil; scrolling = nil
        for child in subviews {
            (child as? TextArtifactPreview)?.cancel()
            ((child as? NSScrollView)?.documentView as? QLPreviewView)?.previewItem = nil
            child.removeFromSuperview()
        }
    }
}

struct TextArtifactPage {
    static let capacity = 16 * 1024
    let index: Int64
    let last: Int64
    let size: Int64
    let text: String

    static func read(_ url: URL, page: Int64) throws -> Self {
        try Source(url).read(page)
    }

    /// One descriptor per background operation. Sequential find reuses its read-ahead buffer.
    final class Source {
        let stamp: ArtifactStamp
        private let fd: Int32
        private let markdown: Bool
        private let singleSmallDocument: Bool
        private let size: Int64
        private let sparse: Bool
        private var hole: Range<Int64> = 0..<0
        private var cache = [UInt8](), base: Int64 = -1
        private let blockSize = 256 * 1024 + 8

        init(_ url: URL, singleSmallDocument: Bool = false) throws {
            self.singleSmallDocument = singleSmallDocument
            markdown = MarkdownArtifact.supports(url)
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                close(fd); throw CocoaError(.fileReadUnsupportedScheme)
            }
            stamp = ArtifactStamp(info)
            self.fd = fd; size = info.st_size
            sparse = info.st_blocks < size / 512
        }

        deinit { close(fd) }
        private func fetch(_ offset: Int64, count: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: count)
            var copied = 0
            while copied < count {
                let read = bytes.withUnsafeMutableBytes { raw in
                    pread(fd, raw.baseAddress!.advanced(by: copied), count - copied, offset + Int64(copied))
                }
                if read < 0 && errno == EINTR { continue }
                if read < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if read == 0 { break }
                copied += read
            }
            bytes.removeLast(count - copied)
            return bytes
        }
        private lazy var header: [UInt8]? = try? fetch(0, count: 4)

        private func bytes(at offset: Int64, count: Int) throws -> ArraySlice<UInt8> {
            if base < 0 || offset < base || offset + Int64(count) > base + Int64(cache.count) {
                base = offset
                cache = try fetch(offset, count: min(blockSize, Int(max(0, size - offset))))
            }
            let start = Int(offset - base)
            return cache[start..<min(cache.count, start + count)]
        }

        private static let zeroes = [UInt8](repeating: 0, count: TextArtifactPage.capacity + 8)
        func isZeroFilled(_ page: Int64) throws -> Bool {
            guard !markdown, size > 128 * 1024 else { return false }
            // Include the longest BOM and any scalar crossing the block edge.
            let offset = page * Int64(TextArtifactPage.capacity)
            let count = min(Self.zeroes.count, Int(max(0, size - offset)))
            guard count > 0 else { return false }
            // A sparse file can represent gigabytes of zeros without storing
            // them. Skip only complete windows, including boundary overlap.
            // All reads use pread, so seeking here cannot disturb the reader.
            if sparse {
                if !hole.contains(offset) {
                    let next = lseek(fd, offset, SEEK_DATA)
                    if next > offset { hole = offset..<next }
                }
                if hole.contains(offset), offset + Int64(count) <= hole.upperBound { return true }
            }
            let data = try bytes(at: offset, count: count)
            guard data.count == count else { return false }
            return data.withUnsafeBytes { block in
                Self.zeroes.withUnsafeBytes { zero in memcmp(block.baseAddress!, zero.baseAddress!, count) == 0 }
            }
        }

        /// Both adjacent windows compute the same cut. Prefer the end of a block,
        /// then a complete line, then a word. Avoid splitting tables and fenced code.
        private func markdownCut(previous: String, current: String, first: Bool) -> (String.Index, String?) {
            var fence: String?
            func observe(_ line: Substring) {
                let trimmed = line.drop(while: { $0 == " " })
                guard let first = trimmed.first, first == "`" || first == "~" else { return }
                let marks = trimmed.prefix(while: { $0 == first })
                guard marks.count >= 3 else { return }
                if let open = fence {
                    if open.first == first, marks.count >= open.count,
                       trimmed.dropFirst(marks.count).allSatisfy(\.isWhitespace) { fence = nil }
                } else { fence = String(marks) }
            }
            // The first fragment may start in the middle of a source line.
            let lines = previous.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for line in lines.dropFirst(first ? 0 : 1).dropLast() { observe(line) }
            if fence == nil && previous.hasSuffix("\n\n") { return (current.startIndex, nil) }
            let carried = lines.last ?? ""
            let limit = current.index(current.startIndex, offsetBy: 4096, limitedBy: current.endIndex) ?? current.endIndex
            let sample = current[..<limit]
            var beginning = sample.startIndex
            var best: (String.Index, String?)?, bestRank = 0
            for index in sample.indices where sample[index].isNewline {
                let line = sample[beginning..<index]
                let whole = beginning == sample.startIndex && !carried.isEmpty ? Substring(String(carried) + line) : line
                observe(whole)
                let end = sample.index(after: index)
                let rank = fence != nil ? 1 : whole.allSatisfy(\.isWhitespace) ? 4 : whole.contains("|") ? 2 : 3
                if rank > bestRank { best = (end, fence); bestRank = rank }
                if rank == 4 { break }
                beginning = end
            }
            if let best { return best }
            let word = sample.firstIndex(where: \.isWhitespace).map { sample.index(after: $0) }
            return (word ?? sample.startIndex, fence)
        }

        func renderMarkdown(_ page: TextArtifactPage, base: URL?) throws -> NSAttributedString {
            guard page.last > 0 else { return try MarkdownArtifact.render(page.text, base: base) }
            var start = page.text.startIndex, fence: String?
            var preceding = ""
            if page.index > 0 {
                let previous = try read(page.index - 1).text
                (start, fence) = markdownCut(previous: previous, current: page.text, first: page.index == 1)
                preceding = String(previous.suffix(4096)) + page.text[..<start]
            }
            var source = String(page.text[start...])
            if page.index < page.last {
                let next = try read(page.index + 1).text
                let (cut, _) = markdownCut(previous: page.text, current: next, first: page.index == 0)
                source += next[..<cut]
            }
            var prefix = fence.map { $0 + "\n" } ?? ""
            let before = preceding.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).last
            let row = source.prefix(while: { !$0.isNewline })
            // A long pipe table can exceed the lookahead. Reintroduce a parser-only
            // heading so its continuation remains a table even after a random seek.
            let table = fence == nil && preceding.last?.isNewline == true && before?.first == "|" && row.first == "|"
            if table {
                let cells = row.split(separator: "|", omittingEmptySubsequences: false)
                let columns = cells.count - 1 - (row.last == "|" ? 1 : 0)
                if (1...128).contains(columns) {
                    prefix = String(repeating: "| x ", count: columns) + "|\n" + String(repeating: "| --- ", count: columns) + "|\n"
                }
            }
            var rendered = try MarkdownArtifact.render(prefix + source, base: base)
            if table, !prefix.isEmpty {
                var body: Int?
                rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { style, range, stop in
                    guard let paragraph = style as? NSParagraphStyle,
                          let cell = paragraph.textBlocks.last as? NSTextTableBlock, cell.startingRow > 0 else { return }
                    body = range.location; stop.pointee = true
                }
                if let body { rendered = rendered.attributedSubstring(from: NSRange(location: body, length: rendered.length - body)) }
                else { rendered = try MarkdownArtifact.render(source, base: base) }
            }
            guard page.index < page.last, let tail = source.last, tail.isWhitespace else { return rendered }
            // Markdown trims trailing whitespace. Keep the actual boundary in the
            // selectable document so joins and whole-file searches agree.
            let separator = tail.isNewline ? "\n" : " "
            if rendered.string.hasSuffix(separator) { return rendered }
            let result = NSMutableAttributedString(attributedString: rendered)
            let style = result.length > 0 ? result.attributes(at: result.length - 1, effectiveRange: nil) : [:]
            result.append(NSAttributedString(string: separator, attributes: [.paragraphStyle: style[.paragraphStyle] ?? NSParagraphStyle.default]))
            return result
        }

        func read(_ page: Int64) throws -> TextArtifactPage {
            guard let header else { throw CocoaError(.fileReadUnknown) }
            let encoding: String.Encoding, bom: Int64
            if header.starts(with: [0xff, 0xfe, 0, 0]) { encoding = .utf32LittleEndian; bom = 4 }
            else if header.starts(with: [0, 0, 0xfe, 0xff]) { encoding = .utf32BigEndian; bom = 4 }
            else if header.starts(with: [0xff, 0xfe]) { encoding = .utf16LittleEndian; bom = 2 }
            else if header.starts(with: [0xfe, 0xff]) { encoding = .utf16BigEndian; bom = 2 }
            else { encoding = .utf8; bom = header.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0 }

            let length = max(0, size - bom)
            let capacity: Int
            if markdown { capacity = length <= 256 * 1024 ? 256 * 1024 : 64 * 1024 }
            else { capacity = singleSmallDocument && length <= 128 * 1024 ? 128 * 1024 : TextArtifactPage.capacity }
            let last = max(0, length - 1) / Int64(capacity)
            let index = min(max(0, page), last)
            let offset = index * Int64(capacity)
            let data = try bytes(at: bom + offset, count: Int(min(length - offset, Int64(capacity + 4))))
            // Assign any scalar straddling a boundary to its preceding page.
            func boundary(_ position: Int) -> Int {
                var i = min(position, data.count)
                if encoding == .utf8 {
                    while i < data.count && i - position < 3 && data[data.startIndex + i] & 0xc0 == 0x80 { i += 1 }
                } else if (encoding == .utf16LittleEndian || encoding == .utf16BigEndian), i + 1 < data.count {
                    let high = data[data.startIndex + i + (encoding == .utf16LittleEndian ? 1 : 0)]
                    if (0xdc...0xdf).contains(high) { i += 2 }
                }
                return i
            }
            let start = index == 0 ? 0 : boundary(0)
            let end = boundary(capacity)
            let slice = data[(data.startIndex + start)..<(data.startIndex + end)]
            let text = String(bytes: slice, encoding: encoding) ?? String(decoding: slice, as: UTF8.self)
            return TextArtifactPage(index: index, last: last, size: size, text: text)
        }
    }
}

final class TextArtifactPreview: NSView, NSTextViewDelegate {
    var onLocalLink: ((URL) -> Bool)?
    var onMarker: ((Int) -> Void)?
    var canComment: (() -> Bool)?
    var onComment: ((ReviewSelection, NSView) -> Void)?
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.isFileURL else { return false }
        if onLocalLink?(url) != true { NSSound.beep() }
        return true
    }
    private static let reads: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "CCS text preview reads"; queue.maxConcurrentOperationCount = 2; queue.qualityOfService = .userInitiated
        return queue
    }()
    private struct Section {
        let index: Int64
        let text: NSAttributedString
    }
    private struct Position {
        let section: Int64
        let offset: Int
    }
    private struct Hit {
        let start: Position
        let end: Position
        let length: Int
    }
    private var request: BlockOperation?, searchRequest: BlockOperation?
    private var file: URL?, sections = [Section]()
    private var stamp: ArtifactStamp?
    private var original: String?
    // Keep at most one complete, unreviewed baseline across a burst of automatic edits.
    private var beforeRefresh: String?
    private var keptVersion: ArtifactStamp?
    private let changes = NSButton(title: "Review changes…", target: nil, action: nil)
    private var comparing: BlockOperation?
    private var last: Int64 = 0
    private var pendingFind: Bool?
    private var hit: Hit?, installing = false, zoom: CGFloat = 1
    private let gutter = SourceLineGutter()
    private lazy var gutterWidth = gutter.widthAnchor.constraint(equalToConstant: 0)
    private var lineRequest: BlockOperation?
    private var prefixes: [Int64: SourceLinePrefix] = [:]
    private var queued = [ReviewSelection]()
    private var rendered: Bool { !format.isHidden && format.selectedSegment == 0 }
    private let comment = SelectionCommentButton()
    var onHTMLPreview: (() -> Void)?
    private let format = WorkspaceControls.documentFormat("Markdown format")
    private let scroll = NSTextView.scrollableTextView()
    private let position = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100)), label = NSTextField(labelWithString: "")
    private let field = NSSearchField(), findBar = NSStackView()
    private var text: NSTextView { scroll.documentView as! NSTextView }

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.delegate = self
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.isEditable = false; text.isSelectable = true; text.isRichText = true
        text.setAccessibilityLabel("Artifact text")
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        position.scrollerStyle = .legacy
        position.target = self; position.action = #selector(seek)
        position.setAccessibilityLabel("Document position")
        position.isHidden = true
        label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
        format.target = self; format.action = #selector(changeFormat)
        let find = PlainButton()
        find.target = self
        find.action = #selector(findOnPage)
        WorkspaceControls.icon(find, "magnifyingglass", "Find in document")
        find.toolTip = "Find in document (⌘F)"
        comment.target = self
        comment.action = #selector(commentSelection)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        changes.target = self
        changes.action = #selector(reviewChanges)
        changes.controlSize = .small
        changes.isHidden = true
        let bar = NSStackView(views: [label, NSView(), changes, find, format])
        field.placeholderString = "Find in document"; field.delegate = self
        field.sendsSearchStringImmediately = true
        let prev = PlainButton(), next = PlainButton()
        WorkspaceControls.icon(prev, "chevron.up", "Previous match")
        WorkspaceControls.icon(next, "chevron.down", "Next match")
        prev.toolTip = "Previous match (⇧⌘G)"
        next.toolTip = "Next match (⌘G)"
        for button in [prev, next] {
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
            button.target = self
        }
        prev.action = #selector(previousMatch)
        next.action = #selector(nextMatch)
        let done = NSButton(title: "Done", target: self, action: #selector(closeFind))
        for view in [field, prev, next, done] { findBar.addArrangedSubview(view) }
        findBar.isHidden = true
        let footer = NSStackView(views: [findBar, bar])
        footer.orientation = .vertical; footer.alignment = .leading
        gutter.text = text
        gutter.onMarker = { [weak self] index in self?.onMarker?(index) }
        gutter.toolTip = "Click a comment marker to review the selection"
        for view in [scroll, position, footer, gutter] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        addSubview(comment)
        let edge = footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        edge.priority = .defaultHigh
        scrollerWidth = position.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            gutter.leadingAnchor.constraint(equalTo: leadingAnchor), gutterWidth,
            gutter.topAnchor.constraint(equalTo: scroll.topAnchor), gutter.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: position.leadingAnchor), scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            position.trailingAnchor.constraint(equalTo: trailingAnchor), position.topAnchor.constraint(equalTo: scroll.topAnchor), position.bottomAnchor.constraint(equalTo: scroll.bottomAnchor), scrollerWidth!,
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), edge, footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            bar.widthAnchor.constraint(equalTo: footer.widthAnchor), findBar.widthAnchor.constraint(equalTo: footer.widthAnchor)])
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        updateCommentButton()
    }

    func textView(_ textView: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard textView === text, !comment.isHidden, textView.selectedRange().length > 0,
              onComment != nil, canComment?() != false else { return menu }
        comment.addToMenu(menu)
        return menu
    }

    override func layout() {
        super.layout()
        gutter.needsDisplay = true
        updateCommentButton()
    }

    // Only measure a single glyph at the end of the selection. A selection can
    // span several pages, even though only one line anchors the action.
    func updateCommentButton() {
        guard !installing else { return }
        let range = text.selectedRange()
        guard range.length > 0, onComment != nil, canComment?() != false,
              let layout = text.layoutManager, let container = text.textContainer,
              NSMaxRange(range) <= layout.textStorage?.length ?? 0 else {
            comment.isHidden = true
            return
        }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let selected = NSIntersectionRange(range, characters)
        guard selected.length > 0 else { comment.isHidden = true; return }
        let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(selected) - 1)
        let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let rect = convert(line.offsetBy(dx: origin.x, dy: origin.y), from: text)
        let viewport = scroll.frame.insetBy(dx: 6, dy: 3)
        guard rect.intersects(viewport), viewport.width >= comment.frame.width else {
            comment.isHidden = true
            return
        }
        let size = comment.frame.size
        var x = rect.maxX + 8, y = rect.midY - size.height / 2
        if x + size.width > viewport.maxX {
            let end = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            x = convert(end.offsetBy(dx: origin.x, dy: origin.y), from: text).midX - size.width / 2
            y = rect.minY - size.height - 4
            if y < viewport.minY { y = rect.maxY + 4 }
        }
        x = max(viewport.minX, min(x, viewport.maxX - size.width))
        y = max(viewport.minY, min(y, viewport.maxY - size.height))
        comment.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        comment.isHidden = false
    }

    func finishComment() {
        text.setSelectedRange(NSRange(location: NSMaxRange(text.selectedRange()), length: 0))
    }

    var canBeginComment: Bool { !comment.isHidden && window?.firstResponder === text && canComment?() != false }

    func beginComment() -> Bool {
        guard canBeginComment else { return false }
        commentSelection()
        return true
    }

    @objc private func commentSelection() {
        let range = text.selectedRange()
        let content = text.string as NSString
        guard let file, range.length > 0, NSMaxRange(range) <= content.length, canComment?() != false else { return }
        let excerpt = content.substring(with: range)
        let address: String
        let start = location(range.location)
        if rendered { address = "Rendered selection" }
        else if let first = gutter.firstNumber {
            let from = first + gutter.lines.index(at: range.location)
            let to = first + gutter.lines.index(at: NSMaxRange(range) - 1)
            address = from == to ? "Line \(from)" : "Lines \(from)–\(to)"
        } else {
            address = "Page \(start.section + 1), offset \(start.offset)"
        }
        let anchor = ReviewSelection.Anchor(section: start.section, offset: start.offset, rendered: rendered)
        onComment?(ReviewSelection(url: file, location: address, excerpt: excerpt, anchor: anchor), comment)
    }

    func setComments(_ selections: [ReviewSelection], excluded: Set<Int> = []) {
        queued = selections
        gutter.excluded = excluded
        updateMarkers()
    }

    private func selectionRange(_ selection: ReviewSelection) -> NSRange? {
        guard selection.url == file, let anchor = selection.anchor, anchor.rendered == rendered,
              let position = offset(Position(section: anchor.section, offset: anchor.offset)) else { return nil }
        let range = NSRange(location: position, length: selection.excerpt.utf16.count)
        let content = text.string as NSString
        guard NSMaxRange(range) <= content.length, content.substring(with: range) == selection.excerpt else { return nil }
        return range
    }

    private func updateMarkers() {
        var markers = [Int: Int]()
        for (index, note) in queued.enumerated() {
            guard let range = selectionRange(note) else { continue }
            // A line can have multiple comments. Prefer its first included one.
            let line = gutter.lines.index(at: range.location)
            if let existing = markers[line], !gutter.excluded.contains(existing) || gutter.excluded.contains(index) { continue }
            markers[line] = index
        }
        gutter.markers = markers
    }

    func navigate(to note: ReviewSelection) {
        guard file == note.url, let anchor = note.anchor else { return }
        cancel()
        hit = nil
        pendingFind = nil
        findBar.isHidden = true
        prefixes.removeAll()
        format.selectedSegment = anchor.rendered ? 0 : 1
        configureFormat()
        // The selection may span all three sections of the reader window.
        load(center: anchor.section + 1, navigation: note)
    }

    private func revealComment(_ note: ReviewSelection) {
        guard let range = selectionRange(note) else {
            text.setSelectedRange(NSRange(location: 0, length: 0))
            label.stringValue = "File changed · Selection unavailable"
            return
        }
        window?.makeFirstResponder(text)
        text.setSelectedRange(range)
        text.scrollRangeToVisible(range)
        text.showFindIndicator(for: range)
    }

    private func updateGutterWidth() {
        gutter.zoom = zoom
        let digits = max(3, String((gutter.firstNumber ?? 1) + gutter.lines.starts.count).count)
        gutterWidth.constant = rendered ? 0 : 24 + ceil(7 * CGFloat(digits) * zoom)
        gutter.needsDisplay = true
    }

    private func installLines(_ document: String, startingAt page: Int64) {
        lineRequest?.cancel()
        guard !rendered, let file else { gutter.markers = [:]; return }
        gutter.lines = SourceLines(document)
        gutter.firstNumber = page == 0 ? 1 : prefixes[page]?.firstNumber(in: document)
        updateGutterWidth()
        updateMarkers()
        guard gutter.firstNumber == nil else { return }
        let previous = prefixes.keys.filter { $0 < page }.max().flatMap { prefixes[$0] } ?? SourceLinePrefix()
        let task = BlockOperation()
        lineRequest = task
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, let source = try? TextArtifactPage.Source(file, singleSmallDocument: true) else { return }
            var prefix = previous
            while prefix.page < page {
                guard !task.isCancelled else { return }
                if (try? source.isZeroFilled(prefix.page)) == true {
                    prefix.endsInCR = false
                    prefix.page += 1
                } else {
                    guard let part = try? source.read(prefix.page), part.index == prefix.page else { return }
                    prefix.advance(part.text)
                }
            }
            let result = prefix
            DispatchQueue.main.async {
                guard let self, self.lineRequest === task, !task.isCancelled else { return }
                self.prefixes[page] = result
                self.gutter.firstNumber = result.firstNumber(in: document)
                self.updateGutterWidth()
                self.lineRequest = nil
            }
        }
        Self.reads.addOperation(task)
    }

    private var scrollerWidth: NSLayoutConstraint?
    required init?(coder: NSCoder) { fatalError() }
    deinit { cancel() }
    func cancel() {
        comparing?.cancel(); comparing = nil
        request?.cancel(); request = nil
        searchRequest?.cancel(); searchRequest = nil
        lineRequest?.cancel(); lineRequest = nil
    }

    var readingBookmark: TopicReadingHistory.Bookmark? {
        guard let stamp, !sections.isEmpty else { return nil }
        let top = location(topOffset())
        return .init(stamp: stamp, section: top.section, offset: top.offset, rendered: rendered)
    }

    func show(_ url: URL, restoring bookmark: TopicReadingHistory.Bookmark? = nil) {
        cancel()
        comment.isHidden = true
        prefixes.removeAll()
        file = url; sections = []; last = 0; hit = nil; pendingFind = nil
        stamp = nil; original = nil; beforeRefresh = nil; keptVersion = nil; changes.isHidden = true
        format.isHidden = onHTMLPreview == nil && !MarkdownArtifact.supports(url)
        format.setAccessibilityLabel(onHTMLPreview == nil ? "Markdown format" : "HTML format")
        format.selectedSegment = onHTMLPreview != nil || (!format.isHidden && bookmark?.rendered == false) ? 1 : 0
        field.stringValue = ""; findBar.isHidden = true
        configureFormat()
        load(center: 0, restoring: bookmark)
    }

    func setZoom(_ factor: CGFloat) {
        guard zoom != factor else { return }
        // TextKit scales the existing layout and selection without re-reading the file.
        let ratio = factor / zoom
        text.scaleUnitSquare(to: NSSize(width: ratio, height: ratio))
        zoom = factor
        updateGutterWidth()
        text.needsLayout = true
    }

    func focusText() { window?.makeFirstResponder(text) }
    var finding: Bool { !findBar.isHidden }
    @objc func findOnPage() { findBar.isHidden = false; window?.makeFirstResponder(field); field.selectText(nil) }
    @objc private func closeFind() {
        searchRequest?.cancel(); searchRequest = nil; pendingFind = nil; findBar.isHidden = true
        window?.makeFirstResponder(text); if let size = fileSize { label.stringValue = size }
    }
    @objc private func previousMatch() { find(previous: true) }
    @objc private func nextMatch() { find(previous: false) }
    @objc private func changeFormat() {
        if let onHTMLPreview {
            if format.selectedSegment == 0 { onHTMLPreview() }
            return
        }
        cancel(); hit = nil
        configureFormat()
        load(center: sections.first?.index ?? 0)
    }

    private func configureFormat() {
        gutter.isHidden = rendered
        text.textContainerInset = rendered ? NSSize(width: 24, height: 18) : NSSize(width: 6, height: 8)
        updateGutterWidth()
    }

    private func renderer() -> (TextArtifactPage, TextArtifactPage.Source) throws -> NSAttributedString {
        let rendered = !format.isHidden && format.selectedSegment == 0
        let ext = file?.pathExtension.lowercased() ?? ""
        let base = onLocalLink == nil ? nil : file?.deletingLastPathComponent()
        return { page, source in
            if rendered { return try source.renderMarkdown(page, base: base) }
            if page.text.utf8.contains(0), !ArtifactTextStyle.extensions.contains(ext) {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return ArtifactTextStyle.render(page.text, extension: ext)
        }
    }

    private var idle: Bool {
        !finding && !installing && comparing == nil && searchRequest == nil &&
            text.selectedRange().length == 0 && window?.attachedSheet == nil &&
            (superview as? ArtifactDocumentPreview)?.canRefresh != false
    }

    func checkForChanges() {
        guard let file, let stamp, comparing == nil else { return }
        let current = ArtifactStamp(file)
        updateChanges(current)
        guard let current, current != stamp, keptVersion != current, request == nil, idle else { return }
        load(center: location(topOffset()).section, preserving: true, automatic: current)
    }

    private func updateChanges(_ current: ArtifactStamp?) {
        let pending = current != stamp
        changes.isHidden = !pending && beforeRefresh == nil
        guard !changes.isHidden else { return }
        changes.isEnabled = current != nil
        changes.title = current == nil ? "File unavailable" : original == nil ? "Reload changed file" : "Review changes…"
        changes.toolTip = pending ? "The file on disk changed while you were reading." : "Review the latest automatic updates."
    }

    @objc private func reviewChanges() {
        guard let file else { return }
        let updated = ArtifactStamp(file) == stamp
        guard let original = updated ? beforeRefresh : original else { reloadChangedFile(); return }
        guard comparing == nil else { return }
        let task = BlockOperation()
        comparing = task
        changes.isEnabled = false
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let source = try? TextArtifactPage.Source(file, singleSmallDocument: true)
            let latest = try? source?.read(0)
            let diff = latest.flatMap { $0.last == 0 ? ArtifactChanges(before: original, after: $0.text) : nil }
            DispatchQueue.main.async {
                guard let self, self.comparing === task else { return }
                self.comparing = nil
                let current = ArtifactStamp(file)
                self.updateChanges(current)
                guard let window = self.window, self.file == file, !self.changes.isHidden,
                      current == source?.stamp, updated == (self.stamp == current) else { return }
                guard let diff else {
                    if latest != nil { self.original = nil; self.updateChanges(current) }
                    else { self.label.stringValue = "Couldn’t read changes" }
                    return
                }
                diff.present(file, in: window, updated: updated) { [weak self] reload in
                    guard let self, self.file == file else { return }
                    if updated {
                        self.beforeRefresh = nil
                        self.updateChanges(ArtifactStamp(file))
                    } else if reload { self.reloadChangedFile() }
                    else { self.keptVersion = current }
                }
            }
        }
        Self.reads.addOperation(task)
    }

    private func reloadChangedFile() {
        cancel()
        hit = nil; pendingFind = nil
        prefixes.removeAll()
        text.setSelectedRange(NSRange(location: 0, length: 0))
        load(center: sections.first?.index ?? 0, preserving: true)
    }

    private var fileSize: String?
    private func load(center: Int64, preserving: Bool = false, reveal: Hit? = nil, bottom: Bool = false,
                      navigation: ReviewSelection? = nil, restoring bookmark: TopicReadingHistory.Bookmark? = nil,
                      automatic: ArtifactStamp? = nil) {
        guard let file else { return }
        request?.cancel()
        let operation = BlockOperation(), render = renderer()
        let cached = preserving ? sections : []
        let cachedStamp = stamp
        request = operation
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result { () -> (TextArtifactPage, [Section], ArtifactStamp, Position?) in
                let source = try TextArtifactPage.Source(file, singleSmallDocument: true)
                // Check the open descriptor, so a replacement at the same path
                // starts at the beginning even if it has exactly the same size.
                let start = bookmark.flatMap { mark -> Position? in
                    guard mark.stamp == source.stamp, mark.section >= 0, mark.offset >= 0 else { return nil }
                    return Position(section: mark.section, offset: mark.offset)
                }
                let middle = try source.read(start?.section ?? center)
                var values = [Section]()
                for index in max(0, middle.index - 1)...min(middle.last, middle.index + 1) {
                    if operation.isCancelled { throw CancellationError() }
                    if cachedStamp == source.stamp, let section = cached.first(where: { $0.index == index }) { values.append(section); continue }
                    let page = index == middle.index ? middle : try source.read(index)
                    values.append(Section(index: index, text: try render(page, source)))
                }
                return (middle, values, source.stamp, start)
            }
            DispatchQueue.main.async {
                guard let self, self.request === operation else { return }
                self.request = nil
                // The user may have started interacting while the new version rendered.
                if let automatic, !self.idle || ArtifactStamp(file) != automatic { return }
                switch result {
                case .failure(let error): self.label.stringValue = error.localizedDescription
                case .success(let (page, values, stamp, start)):
                    if self.stamp != stamp {
                        self.prefixes.removeAll()
                        self.keptVersion = nil
                        let before = self.beforeRefresh ?? self.original
                        self.beforeRefresh = automatic != nil && page.last == 0 && before != page.text ? before : nil
                    }
                    self.stamp = stamp
                    self.original = page.last == 0 ? page.text : nil
                    self.updateChanges(stamp)
                    self.install(values, page: page, preserving: preserving, reveal: reveal, bottom: bottom,
                                 navigation: navigation, start: start)
                }
            }
        }
        Self.reads.addOperation(operation)
    }

    private func offset(_ location: Position) -> Int? {
        var count = 0
        for section in sections {
            if section.index == location.section { return count + min(location.offset, section.text.length) }
            count += section.text.length
        }
        return nil
    }
    private func location(_ offset: Int) -> Position {
        var remaining = max(0, offset)
        for section in sections {
            if remaining < section.text.length { return Position(section: section.index, offset: remaining) }
            remaining -= section.text.length
        }
        return Position(section: sections.last?.index ?? 0, offset: sections.last?.text.length ?? 0)
    }
    private func y(at index: Int) -> CGFloat {
        guard let layout = text.layoutManager, let container = text.textContainer, index < text.string.utf16.count else { return text.bounds.height }
        let glyph = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyph, in: container).minY + text.textContainerOrigin.y
    }
    private func topOffset() -> Int {
        let point = NSPoint(x: text.textContainerOrigin.x + 1, y: scroll.contentView.documentVisibleRect.minY + 1)
        return min(text.string.utf16.count, text.characterIndexForInsertion(at: point))
    }

    private func install(_ values: [Section], page: TextArtifactPage, preserving: Bool, reveal: Hit?,
                         bottom: Bool, navigation: ReviewSelection?, start: Position?) {
        installing = true
        defer { installing = false; updateCommentButton() }
        let oldIndex = topOffset(), anchor = location(oldIndex)
        let delta = preserving ? text.visibleRect.minY - y(at: oldIndex) : 0
        let selection = text.selectedRange()
        let begin = location(selection.location), end = location(NSMaxRange(selection))
        sections = values; last = page.last
        fileSize = ByteCountFormatter.string(fromByteCount: page.size, countStyle: .file)
        label.stringValue = fileSize ?? ""
        position.isHidden = last == 0; position.isEnabled = last > 0
        scrollerWidth?.constant = last == 0 ? 0 : NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        scroll.hasVerticalScroller = true
        // Keep native wheel/momentum and keyboard scrolling. Large files have
        // one separate full-document thumb, independently of the TextKit window.
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.isHidden = last > 0
        let document = NSMutableAttributedString()
        for value in values { document.append(value.text) }
        text.textStorage?.setAttributedString(document)
        installLines(document.string, startingAt: values.first?.index ?? 0)
        if let navigation {
            revealComment(navigation)
        } else if let reveal, let start = offset(reveal.start) {
            let range = NSRange(location: start, length: min(reveal.length, document.length - start))
            text.setSelectedRange(range); text.scrollRangeToVisible(range)
        } else if preserving, let index = offset(anchor) {
            if let a = offset(begin), let b = offset(end), b >= a { text.setSelectedRange(NSRange(location: a, length: b-a)) }
            text.scroll(NSPoint(x: 0, y: max(0, y(at: index) + delta)))
        } else if bottom { text.scrollToEndOfDocument(nil) }
        else {
            let first = start ?? Position(section: page.index, offset: 0)
            if start != nil { layoutSubtreeIfNeeded() }
            let top = y(at: offset(first) ?? 0)
            if start != nil, let container = text.textContainer {
                // AppKit would otherwise clamp the scroll to the last laid-out
                // line. Lay out one viewport beyond the saved line first.
                let viewport = NSRect(x: 0, y: top, width: text.bounds.width, height: scroll.contentSize.height)
                text.layoutManager?.ensureLayout(forBoundingRect: viewport, in: container)
            }
            text.scroll(NSPoint(x: 0, y: top))
        }
        updateScroller()
        if let previous = pendingFind {
            pendingFind = nil
            find(previous: previous)
        }
    }

    private func updateScroller() {
        guard last > 0 else { return }
        let top = location(topOffset())
        let length = sections.first { $0.index == top.section }?.text.length ?? 1
        let fraction = Double(top.section) + Double(top.offset) / Double(max(1, length))
        position.doubleValue = fraction / Double(last + 1)
        position.knobProportion = min(1, (text.visibleRect.height / max(1, text.bounds.height)) * CGFloat(sections.count) / CGFloat(last + 1))
    }

    @objc private func scrolled() {
        gutter.needsDisplay = true
        if text.selectedRange().length > 0 { updateCommentButton() }
        guard !installing, request == nil, last > 0, text.visibleRect.height > 0,
              let first = sections.first?.index, let end = sections.last?.index else { return }
        updateScroller()
        let viewport = text.visibleRect
        let threshold = max(80, viewport.height / 2)
        // After a jump, TextKit can temporarily size the view to the last
        // laid-out line. Paging there would evict the newly selected text.
        if end < last && viewport.maxY >= text.bounds.maxY - threshold,
           let layout = text.layoutManager, let storage = layout.textStorage,
           layout.firstUnlaidCharacterIndex() >= storage.length {
            load(center: end, preserving: true)
        } else if first > 0 && viewport.minY < threshold {
            load(center: first, preserving: true)
        }
    }

    @objc private func seek() {
        switch position.hitPart {
        case .decrementPage, .decrementLine: text.pageUp(nil)
        case .incrementPage, .incrementLine: text.pageDown(nil)
        default:
            let value = position.doubleValue
            load(center: Int64((value * Double(last)).rounded()), bottom: value >= 1)
        }
    }

    func find(previous: Bool) {
        searchRequest?.cancel(); searchRequest = nil
        let query = field.stringValue
        guard let file, !query.isEmpty else { label.stringValue = fileSize ?? ""; hit = nil; return }
        if sections.isEmpty {
            pendingFind = previous
            return
        }
        let render = renderer(), rendered = !format.isHidden && format.selectedSegment == 0
        let start = hit.map { previous ? $0.start : $0.end } ?? location(topOffset())
        let cutoff = start.offset
        let total = last, task = BlockOperation()
        let asciiNeedle = query.utf8.allSatisfy { $0 < 128 } ? Data(query.lowercased().utf8) : nil
        searchRequest = task
        label.stringValue = "Searching…"
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let result = Result { () -> Hit? in
                let source = try TextArtifactPage.Source(file, singleSmallDocument: true)
                var cachedIndex: Int64 = -1, cached = ""
                func content(_ index: Int64) throws -> String {
                    if index == cachedIndex { return cached }
                    let page = try source.read(index)
                    guard page.index == index else { throw CocoaError(.fileReadUnknown) }
                    return rendered ? try render(page, source).string : page.text
                }
                // Each starting position belongs to exactly one section. Include the
                // following text so a match can cross an internal buffer boundary.
                let anchor = min(total, start.section)
                for step in 0...(total + 1) {
                    if task.isCancelled { throw CancellationError() }
                    let index = (anchor + (previous ? -step : step) + 2 * (total + 1)) % (total + 1)
                    if query.utf8.first != 0, try source.isZeroFilled(index) { continue }
                    let match: Hit? = try autoreleasepool {
                        let current = try content(index)
                        let count = current.utf16.count
                        var combined = current
                        var following: [(Int64, Int)] = []
                        let queryLength = query.utf16.count
                        if index < total {
                            let after = try content(index + 1)
                            combined += String(after.prefix(queryLength))
                            following.append((index + 1, after.utf16.count))
                            var next = index + 2
                            while next <= total && combined.utf16.count - count < queryLength {
                                if task.isCancelled { throw CancellationError() }
                                let tail = try content(next)
                                combined += String(tail.prefix(queryLength - (combined.utf16.count - count)))
                                following.append((next, tail.utf16.count))
                                next += 1
                            }
                            if previous { cached = current; cachedIndex = index }
                            else { cached = after; cachedIndex = index + 1 }
                        }
                        var lo = 0, hi = count
                        if step == 0 { if previous { hi = min(hi, cutoff) } else { lo = min(hi, cutoff) } }
                        if step == total + 1 { if previous { lo = min(hi, cutoff) } else { hi = min(hi, cutoff) } }
                        guard hi > lo else { return nil }
                        let options: NSString.CompareOptions = previous ? [.backwards, .caseInsensitive, .literal] : [.caseInsensitive, .literal]
                        let units = combined.utf16.count
                        let upper = min(units, hi - 1 + queryLength)
                        let range: NSRange
                        if let asciiNeedle, units == combined.utf8.count {
                            // Byte and UTF-16 offsets coincide for ASCII. Avoid ICU's
                            // Unicode case-folding search across gigabytes of logs.
                            let haystack = Data(combined.lowercased().utf8)
                            guard let found = haystack.range(of: asciiNeedle, options: previous ? .backwards : [], in: lo..<upper) else { return nil }
                            range = NSRange(location: found.lowerBound, length: found.count)
                        } else {
                            range = (combined as NSString).range(of: query, options: options, range: NSRange(location: lo, length: upper - lo))
                        }
                        guard range.location != NSNotFound, range.location < hi else { return nil }
                        var end = Position(section: index, offset: NSMaxRange(range))
                        var extra = end.offset - count
                        for (section, length) in following where extra >= 0 {
                            end = Position(section: section, offset: min(extra, length))
                            extra -= length
                        }
                        return Hit(start: Position(section: index, offset: range.location), end: end, length: range.length)
                    }
                    if let match { return match }
                }
                return nil
            }
            DispatchQueue.main.async {
                guard let self, self.searchRequest === task else { return }
                self.searchRequest = nil
                do {
                    if let found = try result.get() {
                        self.hit = found; self.load(center: found.start.section, reveal: found)
                    } else { self.label.stringValue = "No matches" }
                } catch { self.label.stringValue = error.localizedDescription }
            }
        }
        Self.reads.addOperation(task)
    }
}

extension TextArtifactPreview: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) { hit = nil; find(previous: false) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { closeFind(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { find(previous: NSEvent.modifierFlags.contains(.shift)); return true }
        return false
    }
}
