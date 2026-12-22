import AppKit
import MarkDownGoCore

/// Line numbers for the source lines the scanner found. Wrapped continuation lines deliberately get
/// no number: Markdown is edited by source line, not by visual line.
final class LineNumberRulerView: NSRulerView {
    private weak var textView: EditorTextView?

    init(textView: EditorTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 38
    }

    required init(coder: NSCoder) { fatalError("not used") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let scrollView = scrollView else { return }
        let visible = scrollView.contentView.bounds
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let anchor = convert(NSZeroPoint, from: textView)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]

        let styled = textView.styled
        var index = styled.lineIndex(forCharacter: charRange.location)
        while index < styled.lines.count {
            let start = styled.lines[index].location
            if start >= NSMaxRange(charRange) { break }
            let glyph = layoutManager.glyphIndexForCharacter(at: start)
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let y = lineRect.minY + anchor.y + textView.textContainerInset.height
            let number = "\(index + 1)" as NSString
            let size = number.size(withAttributes: attributes)
            number.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y), withAttributes: attributes)
            index += 1
        }
    }
}
