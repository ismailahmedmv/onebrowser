import SwiftUI
import WebKit

/// Shows a tab's WKWebView. Give it `.id(tab.id)` so switching tabs swaps views.
struct WebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView.removeFromSuperview()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
