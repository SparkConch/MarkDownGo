import MarkDownGoCore
import WebKit

/// The app and Finder use the same offline assets. Finder loads the HTML string directly
/// so the extension still has readable content if a script or a resource fails to load.
final class PreviewScheme: NSObject, WKURLSchemeHandler {
    static let scheme = "mdg-preview"
    static let pageURL = URL(string: "mdg-preview://page/index.html")!
    var theme = Preferences.theme
    var documentURLProvider: (() -> URL?)?

    static var resourceRoot: URL? {
        Theme.resources.resourceURL?.resolvingSymlinksInPath().appendingPathComponent("preview", isDirectory: true)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == Self.pageURL.host else { return fail(urlSchemeTask) }
        let path = url.path
        if path == "/" || path == "/index.html" {
            let page = Self.shell(theme: theme)
            respond(urlSchemeTask, url: url, data: Data(page.utf8), mime: "text/html")
            return
        }
        let root: URL
        if path.hasPrefix("/vendor/"), let resources = Self.resourceRoot {
            root = resources.appendingPathComponent("vendor", isDirectory: true)
        } else if path.hasPrefix("/images/"), let document = documentURLProvider?(), document.isFileURL,
                  ["png", "jpg", "jpeg", "gif", "webp"].contains(url.pathExtension.lowercased()) {
            root = document.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("images")
        } else { return fail(urlSchemeTask) }
        let file = root.appendingPathComponent(String(path.dropFirst(root.lastPathComponent.count + 2)))
            .standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/"),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return fail(urlSchemeTask) }
        respond(urlSchemeTask, url: url, data: data, mime: Self.mime(for: file.pathExtension.lowercased()))
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    // MARK: - Internals

    private func respond(_ task: WKURLSchemeTask, url: URL, data: Data, mime: String) {
        let response = URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: mime.hasPrefix("text") ? "utf-8" : nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(NSError(domain: "mdg.preview", code: 404, userInfo: [NSLocalizedDescriptionKey: "resource not found"]))
    }

    private static func mime(for ext: String) -> String {
        switch ext {
        case "js": return "text/javascript"
        case "css": return "text/css"
        case "woff2": return "font/woff2"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    static func shell(theme: Theme, body: String? = nil) -> String {
        let nonce = UUID().uuidString
        let padding = body == nil ? "body { padding: 16px 18px 60px; }" : ""
        return """
    <!doctype html>
    <html>
    <head>
    <meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline' mdg-preview:; font-src mdg-preview:; img-src mdg-preview: data:">
    <link rel="stylesheet" href="mdg-preview://page/vendor/katex/katex.min.css">
    <script nonce="\(nonce)" src="mdg-preview://page/vendor/katex/katex.min.js"></script>
    <script nonce="\(nonce)" src="mdg-preview://page/vendor/katex/auto-render.min.js"></script>
    <style>\(theme.css())\n\(padding)</style>
    </head>
    <body>
    <main id="content">\(body ?? "")</main>
    <script nonce="\(nonce)">
    let diagrams;
    function convertMermaid(root) {
      root.querySelectorAll('pre > code.language-mermaid').forEach(function (code) {
        var div = document.createElement('div');
        div.className = 'mermaid';
        div.textContent = code.textContent;
        code.parentElement.replaceWith(div);
      });
    }
    function wrapTables(root) {
      root.querySelectorAll('table').forEach(function (table) {
        if (table.parentElement.classList.contains('table-scroll')) return;
        var wrapper = document.createElement('div');
        wrapper.className = 'table-scroll';
        table.parentNode.insertBefore(wrapper, table);
        wrapper.appendChild(table);
      });
    }
    window.render = function (html) {
      var root = document.getElementById('content');
      if (html !== undefined) root.innerHTML = html;
      anchors = root.querySelectorAll('h1,h2,h3,h4,h5,h6');
      anchors.forEach((h, i) => { if (!h.id) h.id = 'h-' + (i + 1); });
      wrapTables(root);
      if (root.querySelector('code.language-mermaid')) convertMermaid(root);
      if (window.renderMathInElement && /[$\\\\]/.test(root.textContent)) {
        renderMathInElement(root, {
          delimiters: [
            {left: '$$', right: '$$', display: true},
            {left: '\\\\[', right: '\\\\]', display: true},
            {left: '$', right: '$', display: false},
            {left: '\\\\(', right: '\\\\)', display: false}
          ],
          ignoredTags: ['script', 'noscript', 'style', 'textarea', 'pre', 'code', 'option']
        });
      }
      if (root.querySelector('.mermaid')) {
        if (!diagrams) diagrams = new Promise((resolve, reject) => {
          const script = document.createElement('script');
          script.src = 'mdg-preview://page/vendor/mermaid/mermaid.min.js';
          script.nonce = '\(nonce)';
          script.onload = () => {
            mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: '\(theme.id == "ye" ? "dark" : "default")' });
            resolve();
          };
          script.onerror = reject;
          document.head.appendChild(script);
        });
        diagrams.then(() => mermaid.run({ querySelector: '.mermaid' })).catch(console.warn);
      }
    };
    // Scroll binding. Ratio-only syncing drifts whenever the two panes disagree about height
    // (a long fenced block types tall and renders short), so positions are exchanged as
    // "heading index + fraction into that section" and interpolated against real anchor offsets.
    // Cache nodes, never coordinates: wrapping, image loads and resizing can all move headings.
    var anchors = [];
    function anchorY(i) { return anchors[i].getBoundingClientRect().top + window.scrollY; }
    window.scrollToSection = function (index, fraction) {
      const max = document.documentElement.scrollHeight - window.innerHeight;
      if (max <= 0) return;
      if (index >= anchors.length) { window.scrollTo(0, max); return; }
      const start = index < 0 ? 0 : anchorY(index);
      const end = index + 1 < anchors.length ? anchorY(index + 1) : max;
      window.scrollTo(0, start + fraction * Math.max(0, end - start));
    };
    window.currentSection = function () {
      const y = window.scrollY, max = document.documentElement.scrollHeight - window.innerHeight;
      if (y <= 0 || max <= 0) return { index: -1, fraction: 0 };
      if (y >= max - 0.5) return { index: anchors.length, fraction: 1 };
      let low = 0, high = anchors.length;
      while (low < high) {
        const mid = (low + high) >> 1;
        if (anchorY(mid) <= y) low = mid + 1; else high = mid;
      }
      const start = low === 0 ? 0 : anchorY(low - 1);
      const end = low === anchors.length ? max : anchorY(low);
      return { index: low - 1, fraction: (y - start) / Math.max(1, end - start) };
    };
    window.scrollToRatio = function (f) {
      var max = document.documentElement.scrollHeight - window.innerHeight;
      if (max > 0) window.scrollTo(0, Math.max(0, Math.min(1, f)) * max);
    };
    window.currentScrollRatio = function () {
      var max = document.documentElement.scrollHeight - window.innerHeight;
      return max > 0 ? window.scrollY / max : 0;
    };
    // An occluded WebView can deliver scroll events seconds late. Ignore the exact programmatic
    // position rather than dropping genuine user input for a fixed time window.
    let programmedY = null;
    window.suppressScrollReporting = function () { programmedY = window.scrollY; };
    window.addEventListener('scroll', function () {
      if (window.scrollY === programmedY) return;
      programmedY = null;
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.scroll) {
        window.webkit.messageHandlers.scroll.postMessage(window.currentSection());
      }
    }, { passive: true });
    document.addEventListener('click', event => {
      const link = event.target.closest('a');
      if (link && !(link.getAttribute('href') || '').startsWith('#')) event.preventDefault();
    });
    \(body == nil ? "" : "render();")
    </script>
    </body>
    </html>
    """
    }
}
