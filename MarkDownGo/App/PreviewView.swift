import WebKit
import MarkDownGoCore

/// A WKWebView updated in place; only a theme change requires reloading the shell.
final class PreviewView: WKWebView, WKNavigationDelegate {
    struct Section: Equatable {
        var index: Int
        var fraction: Double
    }

    // WKUserContentController retains the handler, so it must not retain the web view.
    private final class ScrollHandler: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let view = message.webView as? PreviewView, let body = message.body as? [String: Any],
                  let index = body["index"] as? Int, let fraction = body["fraction"] as? Double,
                  fraction.isFinite else { return }
            view.onScroll?(Section(index: index, fraction: fraction))
        }
    }

    var onScroll: ((Section) -> Void)?
    private let scheme = PreviewScheme()
    private var ready = false
    private var html: String?
    private var pendingSection: Section?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(scheme, forURLScheme: PreviewScheme.scheme)
        configuration.userContentController.add(ScrollHandler(), name: "scroll")
        super.init(frame: .zero, configuration: configuration)
        navigationDelegate = self
        underPageBackgroundColor = .textBackgroundColor
        load(URLRequest(url: PreviewScheme.pageURL))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(markdown: String, documentURL: @escaping () -> URL?) {
        scheme.documentURLProvider = documentURL
        html = MarkdownToHTML.render(markdown)
        if ready { inject() }
    }

    func scrollToSection(_ section: Section) {
        guard ready else { pendingSection = section; return }
        let fraction = min(1, max(0, section.fraction))
        evaluateJavaScript("scrollToSection(\(section.index), \(fraction)); suppressScrollReporting()", completionHandler: nil)
    }

    func applyTheme() {
        let theme = Preferences.theme
        guard theme != scheme.theme else { return }
        scheme.theme = theme
        ready = false
        load(URLRequest(url: PreviewScheme.pageURL))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        inject()
        if let pendingSection { scrollToSection(pendingSection) }
        pendingSection = nil
    }

    private func inject() {
        guard let html else { return }
        callAsyncJavaScript("render(html)", arguments: ["html": html], in: nil, in: .page) { result in
            #if DEBUG
            if case .failure(let error) = result {
                FileHandle.standardError.write(Data("preview bridge: \(error)\n".utf8))
            }
            #endif
        }
    }

    #if DEBUG
    func debugSimulateUserScroll(to ratio: Double) {
        evaluateJavaScript("scrollToRatio(\(ratio))", completionHandler: nil)
    }

    func debugHeadingOffset(_ index: Int, _ completion: @escaping (Double) -> Void) {
        evaluateJavaScript("document.getElementById('h-\(index)')?.getBoundingClientRect().top") { value, _ in
            completion((value as? NSNumber)?.doubleValue ?? .nan)
        }
    }

    func currentScrollRatio(_ completion: @escaping (Double) -> Void) {
        evaluateJavaScript("currentScrollRatio()") { value, _ in
            completion((value as? NSNumber)?.doubleValue ?? 0)
        }
    }
    #endif
}
