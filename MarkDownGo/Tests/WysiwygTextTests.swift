import XCTest
@testable import MarkDownGoCore

final class WysiwygTextTests: XCTestCase {
    private func make(_ text: String) -> WysiwygText {
        WysiwygText.make(from: text, styled: Styler.style(text))
    }

    func testHeadingMarkRemoved() {
        XCTAssertEqual(make("# Title").string, "Title")
        XCTAssertEqual(make("## 中文标题").string, "中文标题")
    }

    func testEmphasisMarksRemoved() {
        XCTAssertEqual(make("a **bold** b").string, "a bold b")
        XCTAssertEqual(make("x *it* y").string, "x it y")
        XCTAssertEqual(make("~~gone~~").string, "gone")
    }

    func testLinkKeepsTextDropsURL() {
        XCTAssertEqual(make("see [docs](https://example.com/a) now").string, "see docs now")
    }

    func testImageKeepsAltOnly() {
        XCTAssertEqual(make("![图](images/a.png)").string, "图")
    }

    func testQuoteAndFenceMarksRemoved() {
        XCTAssertEqual(make("> quoted").string, "quoted")
        XCTAssertEqual(make("```swift\nlet a = 1\n```").string, "\nlet a = 1\n")
    }

    func testBulletsBecomeDotsAndOrderedNumbersStay() {
        XCTAssertEqual(make("- one\n- two").string, "• one\n• two")
        XCTAssertEqual(make("1. first\n12) second").string, "1. first\n12) second")
    }

    func testTaskBoxes() {
        XCTAssertEqual(make("- [ ] todo").string, "☐ todo")
        XCTAssertEqual(make("- [x] done").string, "☑ done")
        XCTAssertEqual(make("12) [x] done").string, "12) ☑ done")
    }

    func testFrontMatterDropped() {
        let text = "---\ntitle: Hi\n---\n# Body"
        XCTAssertEqual(make(text).string, "Body")
    }

    func testMixedMarkersInHeadingKeepInlineStyles() {
        let content = make("# **Bold** and *italic* ~~gone~~")
        XCTAssertEqual(content.string, "Bold and italic gone")
        XCTAssertEqual(content.tokens.first { $0.kind == .headingText(1) }?.range, NSRange(location: 0, length: 20))
        XCTAssertEqual(content.tokens.first { $0.kind == .strong }?.range, NSRange(location: 0, length: 4))
        XCTAssertEqual(content.tokens.first { $0.kind == .emphasis }?.range, NSRange(location: 9, length: 6))
        XCTAssertEqual(content.tokens.first { $0.kind == .strike }?.range, NSRange(location: 16, length: 4))
    }

    func testQuoteAndInlineStyleRangesOverlapAfterRemapping() {
        let content = make("> **quoted**")
        XCTAssertEqual(content.string, "quoted")
        XCTAssertEqual(content.tokens.map(\.kind), [.quoteText, .strong])
        XCTAssertEqual(content.tokens.map(\.range), [NSRange(location: 0, length: 6),
                                                       NSRange(location: 0, length: 6)])
    }

    func testOutOfOrderInlineTokensAreRemappedWithoutReordering() {
        let content = make("**first** and [second](https://example.com) and ~~third~~")
        XCTAssertEqual(content.string, "first and second and third")

        let visible = content.tokens.filter { $0.kind == .linkText || $0.kind == .strong || $0.kind == .strike }
        XCTAssertEqual(visible.map(\.kind), [.linkText, .strong, .strike])
        XCTAssertEqual(visible.map(\.range), [NSRange(location: 10, length: 6),
                                               NSRange(location: 0, length: 5),
                                               NSRange(location: 21, length: 5)])
    }

    func testEmojiCJKOrderedListAndCRLFPreserveUTF16Offsets() {
        let content = make("## 😀 **café**\r\n12) 中文\r\n- [x] done")
        XCTAssertEqual(content.string, "😀 café\r\n12) 中文\r\n☑ done")
        let bold = content.tokens.first { $0.kind == .strong }
        XCTAssertEqual(bold?.range, NSRange(location: 3, length: 4))
        XCTAssertEqual((content.string as NSString).substring(with: bold!.range), "café")
    }

    func testTokenRangesFollowTheText() {
        let content = make("## Hello **world**")
        XCTAssertEqual(content.string, "Hello world")
        let bold = content.tokens.first { $0.kind == .strong }
        XCTAssertEqual(bold?.range, NSRange(location: 6, length: 5))
        XCTAssertEqual((content.string as NSString).substring(with: bold!.range), "world")
        for token in content.tokens {
            XCTAssertLessThanOrEqual(NSMaxRange(token.range), (content.string as NSString).length)
        }
    }

    func testLargeRepeatedDocumentKeepsFinalTokenInBounds() {
        let sourceLines = (0..<600).map { "## Row \($0) **bold** and [link](https://example.com)" }
        let expectedLines = (0..<600).map { "Row \($0) bold and link" }
        let content = make(sourceLines.joined(separator: "\r\n"))
        XCTAssertEqual(content.string, expectedLines.joined(separator: "\r\n"))

        guard let lastToken = content.tokens.last else {
            XCTFail("Expected the final line's strong token")
            return
        }
        XCTAssertEqual(lastToken.kind, .strong)
        XCTAssertLessThanOrEqual(NSMaxRange(lastToken.range), (content.string as NSString).length)
        XCTAssertEqual((content.string as NSString).substring(with: lastToken.range), "bold")
    }

    func testPlainParagraphHasNoTokens() {
        let content = make("just words")
        XCTAssertEqual(content.string, "just words")
        XCTAssertTrue(content.tokens.isEmpty)
    }
}
