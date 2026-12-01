import AppKit
import SwiftUI
import WebKit

struct MailWebView: NSViewRepresentable {
    let html: String
    let messageID: String
    let remoteResourcesAllowed: Bool
    let isDarkPaper: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = true
        webView.appearance = NSAppearance(
            named: isDarkPaper ? .darkAqua : .aqua
        )
        webView.underPageBackgroundColor = Theme.readingPaperNSColor(
            isLight: !isDarkPaper
        )
        webView.wantsLayer = true
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        if #available(macOS 13.3, *) {
            webView.isInspectable = false
        }
        context.coordinator.loadedKey = renderKey
        context.coordinator.allowsInitialDocumentLoad = true
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let appearance = NSAppearance(
            named: isDarkPaper ? .darkAqua : .aqua
        )
        if webView.appearance?.name != appearance?.name {
            webView.appearance = appearance
        }

        let paperColor = Theme.readingPaperNSColor(
            isLight: !isDarkPaper
        )
        if webView.underPageBackgroundColor?.isEqual(paperColor) != true {
            webView.underPageBackgroundColor = paperColor
        }

        guard context.coordinator.loadedKey != renderKey else {
            return
        }
        context.coordinator.loadedKey = renderKey
        context.coordinator.allowsInitialDocumentLoad = true
        webView.loadHTMLString(html, baseURL: nil)
    }

    private var renderKey: String {
        "\(messageID)-\(remoteResourcesAllowed)"
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedKey: String?
        var allowsInitialDocumentLoad = false

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            if navigationAction.navigationType == .linkActivated {
                if let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
                return
            }

            if allowsInitialDocumentLoad, url?.absoluteString == "about:blank" {
                allowsInitialDocumentLoad = false
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            allowsInitialDocumentLoad = true
            webView.reload()
        }
    }
}
