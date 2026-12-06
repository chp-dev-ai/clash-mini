import AppKit
import CYaml
import Yams

private enum YAMLSyntax {
    enum Kind: Sendable {
        case key, scalar, directive, punctuation, comment

        @MainActor var color: NSColor {
            switch self {
            case .key: return .systemBlue
            case .scalar: return .systemGreen
            case .directive: return .systemPurple
            case .punctuation: return .systemOrange
            case .comment: return .secondaryLabelColor
            }
        }
    }

    struct Highlight: Sendable {
        let range: NSRange
        let kind: Kind
    }

    static func highlights(_ text: String) -> [Highlight] {
        // libyaml indexes Unicode scalars, while TextKit indexes UTF-16 code units.
        var offsets = [0]
        offsets.reserveCapacity(text.utf8.count + 1)
        var offset = 0
        for scalar in text.unicodeScalars {
            offset += scalar.value > 0xFFFF ? 2 : 1
            offsets.append(offset)
        }

        let source = text as NSString
        var parser = yaml_parser_t()
        guard yaml_parser_initialize(&parser) != 0 else { return [] }
        defer { yaml_parser_delete(&parser) }
        let input = text.utf8CString
        return input.withUnsafeBytes { bytes in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return [] }
            yaml_parser_set_input_string(&parser, base, bytes.count - 1)
            var result: [Highlight] = []
            var token = yaml_token_t()
            var key = false
            var scannedThrough = 0
            while yaml_parser_scan(&parser, &token) != 0 {
                let type = token.type
                let start = offsets[min(token.start_mark.index, offsets.count - 1)]
                let end = offsets[min(token.end_mark.index, offsets.count - 1)]
                let kind: Kind
                switch type {
                case YAML_KEY_TOKEN:
                    key = true
                    kind = .punctuation
                case YAML_SCALAR_TOKEN:
                    kind = key ? .key : .scalar
                    key = false
                case YAML_ANCHOR_TOKEN, YAML_ALIAS_TOKEN, YAML_TAG_TOKEN, YAML_VERSION_DIRECTIVE_TOKEN,
                     YAML_TAG_DIRECTIVE_TOKEN, YAML_DOCUMENT_START_TOKEN, YAML_DOCUMENT_END_TOKEN:
                    kind = .directive
                default:
                    kind = .punctuation
                    key = false
                }
                yaml_token_delete(&token)
                guard end > start else {
                    if type == YAML_STREAM_END_TOKEN { break }
                    continue
                }
                appendComments(in: source, from: scannedThrough, to: start, to: &result)
                result.append(Highlight(range: NSRange(location: start, length: end - start), kind: kind))
                scannedThrough = max(scannedThrough, end)
            }
            if scannedThrough < source.length {
                appendComments(in: source, from: scannedThrough, to: source.length, to: &result)
            }
            return result
        }
    }

    private static func appendComments(in text: NSString, from start: Int, to end: Int,
                                       to highlights: inout [Highlight]) {
        guard end > start else { return }
        var position = start
        while position < end {
            let comment = text.range(of: "#", options: [], range: NSRange(location: position, length: end - position))
            guard comment.location != NSNotFound else { return }
            var lineEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: comment)
            let stop = min(lineEnd, end)
            highlights.append(Highlight(range: NSRange(location: comment.location, length: stop - comment.location), kind: .comment))
            position = max(stop, NSMaxRange(comment))
        }
    }

    static func validationError(_ source: String) -> String? {
        do {
            _ = try Configuration.mapping(source)
            return nil
        } catch let error as YamlError {
            switch error {
            case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _),
                 .composer(_, let problem, let mark, _):
                return "\(mark.line):\(mark.column)  \(problem)"
            default:
                return error.description
            }
        } catch {
            return error.localizedDescription
        }
    }
}

@MainActor
private final class YAMLFold: NSTextAttachment {
    let content: NSAttributedString
    let source: String
    let hiddenLines: Int

    init(content: NSAttributedString) {
        self.content = content
        source = YAMLTextView.source(from: content)
        hiddenLines = source.reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
        super.init(data: nil, ofType: nil)
        let cell = NSTextAttachmentCell(textCell: "  …")
        cell.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        attachmentCell = cell
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class YAMLTextView: NSTextView {
    var source: String {
        textStorage.map(Self.source(from:)) ?? string
    }

    fileprivate static func source(from text: NSAttributedString) -> String {
        let displayed = text.string as NSString
        var result = ""
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let fold = value as? YAMLFold {
                for _ in 0..<range.length { result += fold.source }
            } else {
                result += displayed.substring(with: range)
            }
        }
        return result
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return false }
        let text = selectedRanges.map { Self.source(from: storage.attributedSubstring(from: $0.rangeValue)) }
        return pasteboard.setString(text.joined(separator: "\n"), forType: .string)
    }
}

@MainActor
final class YAMLEditor: NSView, NSTextViewDelegate, NSSearchFieldDelegate {
    let textView: YAMLTextView
    private let scroll = NSScrollView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let searchField = NSSearchField()
    private let searchStatus = NSTextField(labelWithString: "")
    private lazy var previousMatch = ActionButton(symbol: "chevron.up", description: T("Previous Match")) { [weak self] in
        self?.findPreviousMatch()
    }
    private lazy var nextMatch = ActionButton(symbol: "chevron.down", description: T("Next Match")) { [weak self] in
        self?.findNextMatch()
    }
    private var searchQuery = ""
    private var searchMatches: [NSRange] = []
    private var activeMatch: Int?
    private var revealingMatch = false
    private var analysis: Task<Void, Never>?
    private var didPositionHorizontalScroll = false
    private var folds: [Int: NSRange] = [:]
    private var folded: [Int: NSRange] = [:]
    private var numbers: [Int: Int] = [:]

    var source: String { textView.source }

    init(source: String, height: CGFloat, wrapsLines: Bool = false) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1_000_000, height: 1_000_000))
        container.widthTracksTextView = wrapsLines
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        textView = YAMLTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)

        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.isHorizontallyResizable = !wrapsLines
        textView.isVerticallyResizable = true
        textView.autoresizingMask = wrapsLines ? [.width] : []
        textView.maxSize = NSSize(width: 1_000_000, height: 1_000_000)
        textView.string = source
        // When the editor takes focus, revealing the caret should show the start of the source.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.setAccessibilityLabel(T("YAML Editor"))
        textView.delegate = self

        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = !wrapsLines
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = textView
        let ruler = YAMLLineRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.editor = self
        ruler.clientView = textView
        ruler.ruleThickness = 57
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        status.font = .systemFont(ofSize: 12)
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        SearchFieldStyle.apply(to: searchField, prompt: T("Search YAML"))
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(updateSearchQuery)
        searchField.sendsSearchStringImmediately = true
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchStatus.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        searchStatus.textColor = .secondaryLabelColor
        searchStatus.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        previousMatch.isEnabled = false
        nextMatch.isEnabled = false
        let searchBar = NSStackView(views: [searchField, searchStatus, previousMatch, nextMatch])
        searchBar.orientation = .horizontal
        searchBar.alignment = .centerY
        searchBar.spacing = 6

        let searchHeight = ActionButton.iconSize
        let fields = NSStackView(views: [searchBar, scroll, status])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 8
        addSubview(fields)
        fields.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            fields.leadingAnchor.constraint(equalTo: leadingAnchor),
            fields.trailingAnchor.constraint(equalTo: trailingAnchor),
            fields.topAnchor.constraint(equalTo: topAnchor),
            fields.bottomAnchor.constraint(equalTo: bottomAnchor),
            searchBar.widthAnchor.constraint(equalTo: fields.widthAnchor),
            searchBar.heightAnchor.constraint(equalToConstant: searchHeight),
            scroll.widthAnchor.constraint(equalTo: fields.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: height - searchHeight - fields.spacing),
            status.widthAnchor.constraint(equalTo: fields.widthAnchor)
        ])
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard window != nil, scroll.hasHorizontalScroller, !didPositionHorizontalScroll else { return }
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        guard clip.bounds.width > 0 else { return }

        didPositionHorizontalScroll = true
        // The clip view can start before x = 0 to account for the line-number ruler.
        var leadingBounds = clip.bounds
        leadingBounds.origin.x = clip.documentRect.minX - clip.bounds.width
        clip.scroll(to: clip.constrainBoundsRect(leadingBounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func textDidChange(_ notification: Notification) {
        refresh()
        guard !revealingMatch, !searchQuery.isEmpty else { return }
        rebuildSearchMatches()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case ("f", .command):
            if window?.makeFirstResponder(searchField) == true {
                searchField.currentEditor()?.selectAll(nil)
                return true
            }
        case ("g", .command) where !searchMatches.isEmpty:
            findNextMatch()
            return true
        case ("g", [.command, .shift]) where !searchMatches.isEmpty:
            findPreviousMatch()
            return true
        default:
            break
        }
        return super.performKeyEquivalent(with: event)
    }

    func controlTextDidChange(_ notification: Notification) {
        updateSearchQuery()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField, commandSelector == #selector(NSResponder.insertNewline(_:)),
              !textView.hasMarkedText() else { return false }
        updateSearchQuery()
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { findPreviousMatch() }
        else { findNextMatch() }
        return true
    }

    @objc private func updateSearchQuery() {
        if (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        let query = searchField.stringValue
        guard query != searchQuery else { return }
        searchQuery = query
        rebuildSearchMatches()
        findNextMatch()
    }

    private func rebuildSearchMatches() {
        searchMatches.removeAll(keepingCapacity: true)
        activeMatch = nil
        clearSearchHighlight()
        if !searchQuery.isEmpty {
            let text = source as NSString
            var start = 0
            while start < text.length {
                let remaining = NSRange(location: start, length: text.length - start)
                let match = text.range(of: searchQuery, options: .caseInsensitive, range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                searchMatches.append(match)
                start = NSMaxRange(match)
            }
        }
        updateSearchStatus()
    }

    private func updateSearchStatus() {
        let hasMatches = !searchMatches.isEmpty
        previousMatch.isEnabled = hasMatches
        nextMatch.isEnabled = hasMatches
        if searchQuery.isEmpty {
            searchStatus.stringValue = ""
        } else if let activeMatch {
            searchStatus.stringValue = String(
                format: T("%@ of %@ matches"),
                (activeMatch + 1).formatted(.number.locale(AppLanguage.formattingLocale)),
                searchMatches.count.formatted(.number.locale(AppLanguage.formattingLocale))
            )
        } else if hasMatches {
            searchStatus.stringValue = searchMatches.count.formatted(.number.locale(AppLanguage.formattingLocale))
        } else {
            searchStatus.stringValue = T("No matches")
        }
    }

    @objc private func findPreviousMatch() {
        guard !searchMatches.isEmpty else { return }
        let index = activeMatch ?? 0
        showSearchMatch(index == 0 ? searchMatches.count - 1 : index - 1)
    }

    @objc private func findNextMatch() {
        guard !searchMatches.isEmpty else { return }
        showSearchMatch(((activeMatch ?? -1) + 1) % searchMatches.count)
    }

    private func showSearchMatch(_ index: Int) {
        guard let storage = textView.textStorage else { return }
        revealingMatch = true
        defer { revealingMatch = false }
        guard let range = reveal(searchMatches[index], in: storage) else { return }
        clearSearchHighlight()
        textView.setSelectedRange(range)
        textView.layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor,
                                                      forCharacterRange: range)
        textView.scrollRangeToVisible(range)
        activeMatch = index
        updateSearchStatus()
    }

    private func clearSearchHighlight() {
        let length = textView.textStorage?.length ?? 0
        textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
    }

    private func reveal(_ match: NSRange, in storage: NSTextStorage) -> NSRange? {
        // Match offsets refer to the YAML source, where each fold occupies its full length.
        while true {
            var hiddenLength = 0
            var containingFold: (range: NSRange, fold: YAMLFold)?
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard let fold = value as? YAMLFold else { return }
                let sourceStart = range.location + hiddenLength
                if sourceStart >= NSMaxRange(match) {
                    stop.pointee = true
                } else if sourceStart + fold.source.utf16.count > match.location {
                    containingFold = (range, fold)
                    stop.pointee = true
                } else {
                    hiddenLength += fold.source.utf16.count - range.length
                }
            }
            guard let containingFold else {
                return NSRange(location: match.location - hiddenLength, length: match.length)
            }
            guard textView.performValidatedReplacement(in: containingFold.range, with: containingFold.fold.content) else {
                return nil
            }
        }
    }

    func validatedSource() throws -> String {
        let source = source
        if let message = YAMLSyntax.validationError(source) { throw AppError(message) }
        return source
    }

    private func refresh() {
        rebuildLines()
        scroll.verticalRulerView?.needsDisplay = true
        analysis?.cancel()
        // The placeholder of a collapsed range occupies one UTF-16 code unit.
        let displayed = textView.string.replacingOccurrences(of: "\u{FFFC}", with: " ")
        let source = source
        analysis = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            let (highlights, error) = await Task.detached(priority: .userInitiated) {
                (YAMLSyntax.highlights(displayed), YAMLSyntax.validationError(source))
            }.value
            guard !Task.isCancelled, let self, let layout = self.textView.layoutManager else { return }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: displayed.utf16.count))
            for item in highlights {
                layout.addTemporaryAttribute(.foregroundColor, value: item.kind.color, forCharacterRange: item.range)
            }
            self.status.stringValue = error ?? T("YAML syntax is valid")
            self.status.textColor = error == nil ? .secondaryLabelColor : .systemRed
        }
    }

    private func rebuildLines() {
        guard let storage = textView.textStorage else { return }
        let text = storage.string as NSString
        folds.removeAll(keepingCapacity: true)
        folded.removeAll(keepingCapacity: true)
        numbers.removeAll(keepingCapacity: true)

        typealias Line = (start: Int, end: Int, indent: Int, mappingKey: Bool)
        var headers: [(line: Line, indentlessSequence: Bool)] = []
        var previous: Line?
        var start = 0
        var lineNumber = 1
        while start < text.length {
            var next = 0
            var end = 0
            text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            numbers[start] = lineNumber
            lineNumber += 1

            if end > start, let fold = storage.attribute(.attachment, at: end - 1, effectiveRange: nil) as? YAMLFold {
                folded[start] = NSRange(location: end - 1, length: 1)
                lineNumber += fold.hiddenLines
            }

            var position = start
            while position < end, text.character(at: position) == 32 { position += 1 }
            if position < end, text.character(at: position) != 35 {
                let indent = position - start
                let line = text.substring(with: NSRange(location: position, length: end - position))
                let sequence = line == "-" || line.hasPrefix("- ") || line.hasPrefix("-\t")
                if let prior = previous {
                    while let header = headers.last,
                          indent < header.line.indent ||
                            (indent == header.line.indent && !(header.indentlessSequence && sequence)) {
                        folds[header.line.start] = NSRange(location: header.line.end, length: prior.end - header.line.end)
                        headers.removeLast()
                    }
                    let indentless = indent == prior.indent && prior.mappingKey && sequence
                    if indent > prior.indent || indentless {
                        if folded[prior.start] == nil { headers.append((prior, indentless)) }
                    }
                }
                let key = line.range(of: " #").map { String(line[..<$0.lowerBound]) } ?? line
                previous = (start, end, indent, !sequence && key.trimmingCharacters(in: .whitespaces).hasSuffix(":"))
            }

            start = next
        }
        if let previous {
            for header in headers {
                folds[header.line.start] = NSRange(location: header.line.end, length: previous.end - header.line.end)
            }
        }
        numbers[text.length] = lineNumber
    }

    fileprivate func lineInfo(at offset: Int) -> (number: Int?, fold: String?) {
        (numbers[offset], folded[offset] != nil ? "▸" : folds[offset] != nil ? "▾" : nil)
    }

    func toggleFold(at line: Int) {
        guard let storage = textView.textStorage else { return }
        if let range = folded[line], let fold = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? YAMLFold {
            _ = textView.performValidatedReplacement(in: range, with: fold.content)
        } else if let range = folds[line], range.length > 0 {
            let fold = YAMLFold(content: storage.attributedSubstring(from: range))
            _ = textView.performValidatedReplacement(in: range, with: NSAttributedString(attachment: fold))
        }
    }
}

@MainActor
private final class YAMLLineRuler: NSRulerView {
    weak var editor: YAMLEditor?
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor else { return }
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        for (location, frame) in visibleLines() where frame.intersects(rect) {
            let info = editor.lineInfo(at: location)
            if let number = info.number {
                let label = String(number) as NSString
                let size = label.size(withAttributes: style)
                label.draw(at: NSPoint(x: 34 - size.width, y: frame.midY - size.height / 2), withAttributes: style)
            }
            if let fold = info.fold {
                let label = fold as NSString
                let size = label.size(withAttributes: style)
                label.draw(at: NSPoint(x: 43, y: frame.midY - size.height / 2), withAttributes: style)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.x >= 37, let editor,
              let line = visibleLines().first(where: { $0.1.minY <= point.y && point.y < $0.1.maxY }) else { return }
        editor.toggleFold(at: line.0)
    }

    private func visibleLines() -> [(Int, NSRect)] {
        guard let textView = editor?.textView, let manager = textView.layoutManager,
              let container = textView.textContainer else { return [] }
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        var lines: [(Int, NSRect)] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { frame, _, _, range, _ in
            let offset = manager.characterIndexForGlyph(at: range.location)
            let inText = frame.offsetBy(dx: origin.x, dy: origin.y)
            let row = self.convert(inText, from: textView)
            lines.append((offset, NSRect(x: 0, y: row.minY, width: self.bounds.width, height: row.height)))
        }
        if manager.extraLineFragmentTextContainer === container {
            let frame = manager.extraLineFragmentRect.offsetBy(dx: origin.x, dy: origin.y)
            let row = convert(frame, from: textView)
            lines.append((textView.string.utf16.count, NSRect(x: 0, y: row.minY, width: bounds.width, height: row.height)))
        }
        return lines
    }
}
