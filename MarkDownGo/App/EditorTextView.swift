import AppKit
import MarkDownGoCore

/// The source editor. One NSTextView for all three modes; WYSIWYG only changes attributes (markers
/// become invisible ink outside the caret's line, SPEC Q24).
///
/// TextKit 1 on purpose: attribute edits go through `textStorage`, and touching `textStorage` on a
/// TextKit 2 view downgrades it to TK1 anyway — explicit beats silent (SPEC §3).
final class EditorTextView: NSTextView, NSTextStorageDelegate {
    var onChange: ((String) -> Void)?
    var documentURLProvider: (() -> URL?)?
    weak var ruler: LineNumberRulerView?

    var wysiwyg = false {
        didSet {
            guard wysiwyg != oldValue else { return }
            invalidateHeadingTops()
            visibleLine = caretLine
            applyMarkers(on: styled.tokens.indices, visibleLine: visibleLine)
        }
    }
    private(set) var styled: StyledText = .empty
    private var visibleLine = -1
    private var caretLine: Int { wysiwyg ? styled.lineIndex(forCharacter: selectedRange().location) : -1 }
    private var pendingEdit: (range: NSRange, delta: Int)?
    private var fontSize = CGFloat(Preferences.fontSize)
    private var styles: [StyleKind: [NSAttributedString.Key: Any]] = [:]
    private lazy var hiddenMarker: [NSAttributedString.Key: Any] = [
        .paragraphStyle: bodyStyle, .foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.1),
    ]
    private let imageStore = ImageStore()
    private let bodyStyle: NSMutableParagraphStyle

    /// NSTextView's designated initializer — the one AppKit routes `init(frame:)` through. Anything
    /// else leaves the class half-initialised and crashes on first use.
    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.paragraphSpacing = 6
        bodyStyle = style
        super.init(frame: frameRect, textContainer: container)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Explicit TextKit 1 text system: storage → layout manager → container that tracks the width.
    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        self.init(frame: NSRect(x: 0, y: 0, width: 640, height: 480), textContainer: container)
    }

    private func setup() {
        textStorage?.delegate = self
        allowsUndo = true
        isRichText = false
        importsGraphics = false
        usesFindBar = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = false
        textContainerInset = NSSize(width: 18, height: 16)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainer?.widthTracksTextView = true
        textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        applyPreferences()
    }

    func applyPreferences() {
        let wrap = Preferences.softWrap
        textContainer?.widthTracksTextView = wrap
        isHorizontallyResizable = !wrap
        enclosingScrollView?.hasHorizontalScroller = !wrap
        if !wrap {
            textContainer?.containerSize.width = .greatestFiniteMagnitude
        } else if let clip = enclosingScrollView?.contentView {
            setFrameSize(NSSize(width: clip.bounds.width, height: bounds.height))
        }
        invalidateHeadingTops()
        if fontSize != CGFloat(Preferences.fontSize) {
            fontSize = CGFloat(Preferences.fontSize)
            styles.removeAll()
            applyStyles(on: styled.lines.indices)
        }
        needsDisplay = true
    }

    func setMarkdown(_ text: String) {
        string = text
        pendingEdit = nil
        restyle()
    }

    // MARK: - Change pipeline

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // Multiple separate storage events (e.g. replace-all) need a fresh scan.
        pendingEdit = pendingEdit == nil ? (editedRange, delta) : (NSRange(location: NSNotFound, length: 0), 0)
    }

    override func didChangeText() {
        super.didChangeText()
        restyle()
        onChange?(string)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard wysiwyg, pendingEdit == nil else { return }
        let previousLine = visibleLine
        let line = caretLine
        guard line != previousLine else { return }
        visibleLine = line
        applyMarkers(on: [previousLine, line], visibleLine: line)
    }

    // MARK: - Styling

    private func restyle() {
        invalidateHeadingTops()
        defer { pendingEdit = nil; ruler?.needsDisplay = true }
        if let edit = pendingEdit, edit.range.location != NSNotFound, let storage = textStorage,
           (!wysiwyg || styled.lineIndex(forCharacter: edit.range.location) == visibleLine),
           let changed = Styler.update(&styled, in: storage.mutableString, editedRange: edit.range, delta: edit.delta) {
            visibleLine = caretLine
            applyStyles(on: changed)
            if wysiwyg && !changed.contains(visibleLine) { applyMarkers(on: [visibleLine], visibleLine: visibleLine) }
        } else {
            styled = Styler.style(string)
            visibleLine = caretLine
            applyStyles(on: styled.lines.indices)
        }
    }

    private func applyStyles(on lines: Range<Int>) {
        guard let storage = textStorage, !lines.isEmpty else { needsDisplay = true; return }
        let start = styled.lines[lines.lowerBound].location
        let end = lines.upperBound < styled.lines.count ? styled.lines[lines.upperBound].location : storage.length
        let undo = undoManager
        undo?.disableUndoRegistration()
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: NSRange(location: start, length: end - start))
        for index in lines {
            let visible = (index == visibleLine)
            for token in styled.tokens[index] { apply(token, visible: visible) }
        }
        storage.endEditing()
        undo?.enableUndoRegistration()
    }

    /// Mode switches and caret moves only change marker visibility; text-token styling is stable,
    /// so re-running the whole document here was the visible stall when switching modes.
    private func applyMarkers<S: Sequence>(on lines: S, visibleLine: Int) where S.Element == Int {
        guard let storage = textStorage else { return }
        let undo = undoManager
        undo?.disableUndoRegistration()
        storage.beginEditing()
        for index in lines where styled.tokens.indices.contains(index) {
            for token in styled.tokens[index] where token.kind.isMarker {
                apply(token, visible: index == visibleLine)
            }
        }
        storage.endEditing()
        undo?.enableUndoRegistration()
        needsDisplay = true
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.textColor, .paragraphStyle: bodyStyle]
    }

    private func apply(_ token: StyleToken, visible: Bool) {
        guard let storage = textStorage, NSMaxRange(token.range) <= storage.length else { return }
        if wysiwyg && token.kind.isMarker && !visible {
            storage.setAttributes(hiddenMarker, range: token.range)
            return
        }
        if let cached = styles[token.kind] {
            storage.setAttributes(cached, range: token.range)
            return
        }
        let manager = NSFontManager.shared
        var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: bodyStyle, .foregroundColor: NSColor.textColor]
        var font = NSFont.systemFont(ofSize: fontSize)

        switch token.kind {
        case .headingMark(let level):
            font = headingFont(level).withSize(max(headingFont(level).pointSize * 0.55, 1))
            attributes[.foregroundColor] = NSColor.systemGray
        case .headingText(let level):
            font = headingFont(level)
            attributes[.foregroundColor] = headingColor(level)
        case .quoteMark:
            attributes[.foregroundColor] = NSColor.systemGray
        case .quoteText:
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
        case .listMark, .taskMark, .fenceMark:
            attributes[.foregroundColor] = NSColor.systemGray
        case .codeBlock, .codeSpan:
            font = NSFont.monospacedSystemFont(ofSize: fontSize - 1, weight: .regular)
            attributes[.foregroundColor] = NSColor.systemTeal
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor
        case .strong, .strongMark:
            font = manager.convert(NSFont.systemFont(ofSize: fontSize), toHaveTrait: .boldFontMask)
            attributes[.foregroundColor] = token.kind == .strong ? NSColor.textColor : NSColor.systemGray
        case .emphasis, .emphasisMark:
            font = manager.convert(NSFont.systemFont(ofSize: fontSize), toHaveTrait: .italicFontMask)
            attributes[.foregroundColor] = token.kind == .emphasis ? NSColor.textColor : NSColor.systemGray
        case .strike, .strikeMark:
            attributes[.foregroundColor] = token.kind == .strike ? NSColor.secondaryLabelColor : NSColor.systemGray
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        case .linkText, .urlText:
            attributes[.foregroundColor] = NSColor.controlAccentColor
        case .linkURL:
            font = NSFont.systemFont(ofSize: max(fontSize - 2, 9))
            attributes[.foregroundColor] = NSColor.systemGray
        case .linkMark, .imageMark:
            attributes[.foregroundColor] = NSColor.systemGray
        case .frontMatter:
            font = NSFont.monospacedSystemFont(ofSize: max(fontSize - 2, 9), weight: .regular)
            attributes[.foregroundColor] = NSColor.systemGray
        case .horizontalRule:
            attributes[.foregroundColor] = NSColor.systemGray
        }

        attributes[.font] = font
        styles[token.kind] = attributes
        storage.setAttributes(attributes, range: token.range)
    }

    private func headingFont(_ level: Int) -> NSFont {
        let sizes: [CGFloat] = [0, 26, 22, 19, 17, 15, 15]
        let size = (level >= 1 && level <= 6) ? sizes[level] : 15
        return NSFont.boldSystemFont(ofSize: size + (fontSize - 15))
    }

    private func headingColor(_ level: Int) -> NSColor {
        switch level {
        case 1: return .controlAccentColor
        case 2: return .systemBlue
        case 3: return .systemIndigo
        case 4: return .systemTeal
        default: return .secondaryLabelColor
        }
    }

    // MARK: - Scroll ratio (bound to the preview)

    var scrollRatio: Double {
        guard let scroll = enclosingScrollView, let documentView = scroll.documentView else { return 0 }
        let maxOffset = documentView.bounds.height - scroll.contentView.bounds.height
        guard maxOffset > 1 else { return 0 }
        return min(1, max(0, scroll.contentView.bounds.origin.y / maxOffset))
    }

    func scrollToRatio(_ ratio: Double) {
        guard let scroll = enclosingScrollView, let documentView = scroll.documentView else { return }
        let maxOffset = documentView.bounds.height - scroll.contentView.bounds.height
        guard maxOffset > 0 else { return }
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x,
                                             y: min(maxOffset, max(0, ratio) * maxOffset)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func scrollToOffset(_ y: CGFloat) {
        guard let scroll = enclosingScrollView, let documentView = scroll.documentView else { return }
        let maxOffset = max(0, documentView.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x,
                                             y: min(maxOffset, max(0, y))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: - Section mapping (shared vocabulary with the preview's heading anchors)

    /// Y offset of a source position, laid out on demand so it is correct before first display.
    func offsetY(forCharacter location: Int) -> CGFloat {
        guard let manager = layoutManager, let length = textStorage?.length, length > 0 else { return 0 }
        let clamped = min(max(0, location), length - 1)
        manager.ensureLayout(forCharacterRange: NSRange(location: clamped, length: 1))
        let glyph = manager.glyphIndexForCharacter(at: clamped)
        return textContainerOrigin.y + manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    // A divider drag rewraps text without changing a single character. Cache only the anchors
    // we visit, and only for the actual width TextKit used to lay out this revision.
    private var headingTops: [Int: CGFloat] = [:]
    private var layoutWidth: CGFloat = 0

    private func top(_ heading: Heading) -> CGFloat {
        let width = textContainer?.containerSize.width ?? bounds.width
        if layoutWidth != width {
            invalidateHeadingTops()
            layoutWidth = width
        }
        if let y = headingTops[heading.lineStart] { return y }
        let y = offsetY(forCharacter: heading.lineStart)
        headingTops[heading.lineStart] = y
        return y
    }

    func invalidateHeadingTops() { headingTops.removeAll(keepingCapacity: true) }

    /// Index -1 is the preamble. With no headings it spans the whole scrollable range.
    func currentSection(headings: [Heading]) -> PreviewView.Section {
        guard let clip = enclosingScrollView?.contentView else { return .init(index: -1, fraction: 0) }
        let y = clip.bounds.minY, limit = bounds.height - clip.bounds.height
        guard y > 0, limit > 0 else { return .init(index: -1, fraction: 0) }
        if y >= limit - 0.5 { return .init(index: headings.count, fraction: 1) }
        var low = 0, high = headings.count
        while low < high {
            let mid = (low + high) / 2
            if top(headings[mid]) <= y { low = mid + 1 } else { high = mid }
        }
        let start = low == 0 ? 0 : top(headings[low - 1])
        let end = low == headings.count ? limit : top(headings[low])
        return .init(index: low - 1, fraction: (y - start) / max(1, end - start))
    }

    func scrollToSection(_ section: PreviewView.Section, headings: [Heading]) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let index = max(-1, min(section.index, headings.count))
        let limit = max(0, bounds.height - clip.bounds.height)
        guard index < headings.count else { scrollToOffset(limit); return }
        let start = index < 0 ? 0 : top(headings[index])
        let end = index + 1 < headings.count ? top(headings[index + 1]) : limit
        scrollToOffset(start + min(1, max(0, section.fraction)) * max(0, end - start))
    }

    // MARK: - Navigation

    func jump(toLineStart location: Int) {
        let length = (string as NSString).length
        let target = min(max(0, location), length)
        setSelectedRange(NSRange(location: target, length: 0))
        scrollRangeToVisible(NSRange(location: target, length: min(1, max(0, length - target))))
        window?.makeFirstResponder(self)
    }

    // MARK: - Empty-document hint

    /// Drawn, never inserted: a real placeholder string would be saved into the file.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let hint = L("editor.placeholder") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let origin = textContainerOrigin
        hint.draw(at: NSPoint(x: origin.x + (textContainer?.lineFragmentPadding ?? 0),
                              y: origin.y + 2),
                  withAttributes: attributes)
    }

    // MARK: - Images

    override func paste(_ sender: Any?) {
        if insertImage(from: NSPasteboard.general, type: .png) || insertImage(from: NSPasteboard.general, type: .tiff) {
            return
        }
        super.paste(sender)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .fileURL, insertImageFile(from: pboard) { return true }
        return super.readSelection(from: pboard, type: type)
    }

    private func insertImage(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let data = pasteboard.data(forType: type), let image = NSImage(data: data) else { return false }
        let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) ?? data
        return insertImageData(png, fileExtension: ImageStore.fileExtension(for: png))
    }

    private func insertImageFile(from pasteboard: NSPasteboard) -> Bool {
        guard let value = pasteboard.propertyList(forType: .fileURL) as? String,
              let url = URL(string: value),
              ["png", "jpg", "jpeg", "gif", "webp"].contains(url.pathExtension.lowercased()),
              let data = try? Data(contentsOf: url) else { return false }
        return insertImageData(data, fileExtension: ImageStore.fileExtension(for: data))
    }

    private func insertImageData(_ data: Data, fileExtension: String) -> Bool {
        do {
            let markdown = try imageStore.markdown(
                for: data,
                fileExtension: fileExtension,
                documentURL: documentURLProvider?(),
                mode: Preferences.imageMode
            )
            insertText(markdown, replacementRange: selectedRange())
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }
}
