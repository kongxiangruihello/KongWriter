import SwiftUI
import WebKit

struct HTMLPreviewPane: View {
    let source: String
    @State private var failed = false

    var body: some View {
        if source.utf8.count > SourceMarkup.previewLimit || failed {
            SourcePreviewPane(blocks: SourceMarkup.blocks(source, kind: .html))
        } else {
            OfflineHTMLPreview(source: source, failed: $failed)
        }
    }
}

private struct OfflineHTMLPreview: NSViewRepresentable {
    let source: String
    @Binding var failed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(failed: $failed) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.loadHTMLString("""
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer"></head><body></body></html>
        """, baseURL: nil)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.update(source, in: web)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.navigationDelegate = nil
        web.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let failed: Binding<Bool>
        private var ready = false
        private var pending = ""
        private var rendered: String?

        init(failed: Binding<Bool>) { self.failed = failed }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard !ready, action.navigationType == .other, action.targetFrame?.isMainFrame == true,
                  action.request.url?.absoluteString == "about:blank" else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            update(pending, in: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed.wrappedValue = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed.wrappedValue = true
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed.wrappedValue = true
        }

        func update(_ source: String, in web: WKWebView) {
            pending = source
            guard ready, rendered != source else { return }
            rendered = source
            web.callAsyncJavaScript(Self.render, arguments: ["source": source], in: nil, in: .defaultClient) {
                [weak self] result in
                if case .failure = result { self?.failed.wrappedValue = true }
            }
        }

        // The editor supplies data only. Keep the policy in the permanent shell and
        // import inert nodes into it using fixed code in a separate content world.
        private static let render = """
        const doc = new DOMParser().parseFromString(source, 'text/html');
        for (const el of doc.querySelectorAll('script,meta,base,link,template,noscript,iframe,frame,frameset,object,embed,applet,audio,video,source,track')) {
            el.remove();
        }
        const blocked = new Set(['src','srcset','href','xlink:href','action','formaction','autofocus',
                                 'contenteditable','ping','background','poster','srcdoc','download']);
        for (const el of doc.querySelectorAll('*')) {
            for (const attr of el.getAttributeNames()) {
                const name = attr.toLowerCase();
                if (name.startsWith('on') || blocked.has(name)) el.removeAttribute(attr);
            }
        }
        const y = window.scrollY;
        for (const name of ['style','class','id','lang','dir']) {
            const value = doc.documentElement.getAttribute(name);
            if (value === null) document.documentElement.removeAttribute(name);
            else document.documentElement.setAttribute(name, value);
        }
        document.head.querySelectorAll('style').forEach(el => el.remove());
        for (const style of doc.head.querySelectorAll('style')) {
            document.head.appendChild(document.importNode(style, true));
        }
        document.body.replaceWith(doc.body ? document.importNode(doc.body, true) : document.createElement('body'));
        window.scrollTo(0, y);
        return true;
        """
    }
}
