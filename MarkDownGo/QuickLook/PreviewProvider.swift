import AppKit
import MarkDownGoCore
import Quartz
import WebKit

/// Finder preview for Markdown files.
///
/// Four rules, each one cost a debugging session:
///  1. **Never show a blank panel.** Every failure path ends in visible text (error message, or the
///     raw source). A blank QuickLook window tells the user nothing and looks like a broken app.
///  2. **Read the file with a security-scoped URL.** A sandboxed extension only gets a
///     security-scoped URL from QuickLook; without `startAccessingSecurityScopedResource` the read
///     fails and the panel stays empty.
///  3. **Lay out with frames and autoresizing, not Auto Layout**, and give every scroll view its
///     frame *before* asking for `contentSize`. The host resizes this view after
///     `preparePreviewOfFile` returns, and a child sized from a zero-frame scroll view draws nothing.
///  4. **WebKit needs `com.apple.security.network.client`** even for local HTML — without it the web
///     view never commits a load inside the `quicklook-preview` sandbox and the panel stays blank
///     (see MarkDownGoQuickLook.entitlements).
final class PreviewProvider: NSViewController, QLPreviewingController {
    private var contentView: NSView?

    // MARK: - QLPreviewingController

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let text = try TextEncoding.decode(Data(contentsOf: url)).text
            let (mode, theme) = Preferences.extensionSettings()
            switch mode {
            case .rendered:
                showRendered(text, theme: theme, url: url)
            case .wysiwyg:
                showWysiwyg(text, theme: theme)
            case .code:
                showText(NSAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
                    .foregroundColor: NSColor.textColor,
                ]))
            }
        } catch {
            showText(NSAttributedString(string: error.localizedDescription, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        handler(nil)
    }

    private func showText(_ content: NSAttributedString, paper: NSColor = .textBackgroundColor,
                          inset: NSSize = NSSize(width: 14, height: 12)) {
        // Frame first: `contentSize` is meaningless until the scroll view has bounds.
        let scroll = NSScrollView(frame: view.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = paper

        let contentSize = scroll.contentSize
        let textView = NSTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.textStorage?.setAttributedString(content)
        textView.backgroundColor = paper
        textView.drawsBackground = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = inset
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: contentSize.width,
                                                      height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        scroll.documentView = textView
        install(scroll)
    }

    // MARK: - Rendered mode

    private func showRendered(_ text: String, theme: Theme, url: URL) {
        let scheme = PreviewScheme()
        scheme.documentURLProvider = { url }
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(scheme, forURLScheme: PreviewScheme.scheme)
        let web = WKWebView(frame: view.bounds, configuration: configuration)
        let body = MarkdownToHTML.render(text).replacingOccurrences(
            of: "<img src=\"images/", with: "<img src=\"mdg-preview://page/images/"
        )
        web.loadHTMLString(PreviewScheme.shell(theme: theme, body: body), baseURL: PreviewScheme.resourceRoot)
        install(web)
    }

    // MARK: - WYSIWYG mode

    /// Reading view: the editor's own scanner decides what is text and what is syntax, markers are
    /// removed (not just made invisible), and the theme's paper and ink carry the colour. No WebKit,
    /// so this opens instantly — but it also means no images, tables or math: those stay as text,
    /// exactly like the in-app ⌘3 mode (SPEC Q19).
    private func showWysiwyg(_ text: String, theme: Theme) {
        let content = WysiwygText.make(from: text, styled: Styler.style(text))
        let ink = theme.inkColor
        let paper = theme.paperColor
        let body = NSMutableParagraphStyle()
        body.lineSpacing = 4
        body.paragraphSpacing = 8

        let attributed = NSMutableAttributedString(
            string: content.string,
            attributes: [
                .font: NSFont.systemFont(ofSize: Self.bodySize),
                .foregroundColor: ink,
                .paragraphStyle: body,
            ]
        )
        var styles: [StyleKind: [NSAttributedString.Key: Any]] = [:]
        for token in content.tokens {
            if styles[token.kind] == nil { styles[token.kind] = attributes(for: token.kind, ink: ink) }
            attributed.addAttributes(styles[token.kind] ?? [:], range: token.range)
        }
        showText(attributed, paper: paper, inset: NSSize(width: 32, height: 28))
    }

    private static let bodySize: CGFloat = 16

    private func attributes(for kind: StyleKind,
                            ink: NSColor) -> [NSAttributedString.Key: Any] {
        let bold = NSFontManager.shared
        switch kind {
        case .headingText(let level):
            let sizes: [CGFloat] = [0, 26, 22, 19, 17, 16, 16]
            let size = (level >= 1 && level <= 6) ? sizes[level] : Self.bodySize
            return [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: ink]
        case .quoteText:
            return [.foregroundColor: ink.withAlphaComponent(0.72)]
        case .codeBlock, .codeSpan:
            return [.font: NSFont.monospacedSystemFont(ofSize: Self.bodySize - 1, weight: .regular),
                    .foregroundColor: ink.withAlphaComponent(0.85),
                    .backgroundColor: ink.withAlphaComponent(0.07)]
        case .strong:
            return [.font: bold.convert(NSFont.systemFont(ofSize: Self.bodySize), toHaveTrait: .boldFontMask)]
        case .emphasis:
            return [.font: bold.convert(NSFont.systemFont(ofSize: Self.bodySize), toHaveTrait: .italicFontMask)]
        case .strike:
            return [.foregroundColor: ink.withAlphaComponent(0.6),
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue]
        case .linkText, .urlText:
            return [.foregroundColor: NSColor.linkColor]
        case .horizontalRule:
            return [.foregroundColor: ink.withAlphaComponent(0.35)]
        default:
            return [:]
        }
    }
    // MARK: - Hosting

    private func install(_ child: NSView) {
        contentView?.removeFromSuperview()
        child.frame = view.bounds
        child.autoresizingMask = [.width, .height]
        view.addSubview(child)
        contentView = child
        preferredContentSize = NSSize(width: 820, height: 600)
    }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 600))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        view = container
    }
}
