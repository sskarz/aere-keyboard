import SwiftUI
#if DEBUG
import WebKit
#endif

extension View {
    /// DEBUG only: `--web-form-test` replaces the app's UI with a web page holding a two-field form, so the UI tests
    /// can focus a web field (WebKit's form assistant bar, "^ v ✓", comes up over the keyboard) in the target app.
    /// Safari's web fields can't be focused by XCUITest in iPhone Duo split view. A no-op otherwise (and in Release).
    @ViewBuilder
    func webFormTestLaunchOverride() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--web-form-test") {
            WebFormTestPage()
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
/// A web form like the one on the owner's screenshot (two text fields and a button).
private struct WebFormTestPage: UIViewRepresentable {
    static let html = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>body{font:18px -apple-system;padding:16px 24px;margin:0;background:#f7f7f8}
    input{display:block;width:90%;font-size:18px;padding:10px;margin:6px 0 20px;border:1px solid #999;border-radius:6px}
    </style></head><body>
    <p>Please enter the codes you were provided below.</p>
    <label for="notice">Notice ID</label><input id="notice" aria-label="Notice ID">
    <label for="code">Confirmation Code</label><input id="code" aria-label="Confirmation Code">
    <label for="otc">One-time code</label><input id="otc" aria-label="One-time code" autocomplete="one-time-code">
    <label for="user">Email</label><input id="user" type="email" aria-label="Email" autocomplete="username">
    <button>Submit</button>
    </body></html>
    """

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.accessibilityIdentifier = "webFormTest"
        webView.loadHTMLString(Self.html, baseURL: URL(string: "https://form-test.example/"))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
