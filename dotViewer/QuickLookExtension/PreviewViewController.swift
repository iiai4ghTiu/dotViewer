import AppKit
@preconcurrency import QuickLookUI
import OSLog
import Shared
import WebKit

/// Quick Look front-end for Markdown, view-based.
///
/// Why Markdown needs its own extension: Quick Look renders a data-based HTML reply in its own
/// `com.apple.qldisplay.Web2` WebView, and that host turns JavaScript off for exactly two content
/// types — `net.daringfireball.markdown` and `net.ia.markdown`. The page's whole control layer
/// (RAW/RENDERED, table of contents, find, copy) is bound from one inline `<script>`, so with
/// scripting off the buttons render and do nothing. Every other type dotViewer draws keeps
/// scripting on this path, which is why the fix is scoped to these two UTIs rather than applied
/// to the extension as a whole.
///
/// Owning the WebView is what restores them: a view-based preview gets an `NSViewController` of
/// its own, and the `WKWebView` it creates keeps scripting on regardless of the file's UTI. The
/// HTML itself is unchanged — it still comes from `PreviewContentBuilder`, so this file and the
/// ⌥Space panel (which already hosts a `WKWebView`) keep drawing from one pipeline.
///
/// The split matters for behaviour, not just tidiness. Once Quick Look selects a view-based
/// controller it cannot be handed back, so `PreviewContentBuilder.systemFallback` — video,
/// binary, unknown files — would lose `QLPreviewReply(fileURL:)` and go blank. Those types stay
/// in `QuickLookDataExtension`, which keeps the old reply path untouched.
///
/// This depends on two entitlements, both verified in a standalone view-based appex spike:
/// without `network.client` the WebContent process is denied its Mach handshake and terminates on
/// the first load, which is the blank-preview failure recorded in KI-009.
final class PreviewViewController: NSViewController, QLPreviewingController {
    private static let logger = Logger(subsystem: "com.stianlars1.dotViewer", category: "QuickLookPreview")

    private var webView: WKWebView?
    private var completion: ((Error?) -> Void)?

    // MARK: - QLPreviewingController

    /// Quick Look calls this on the main thread, but `QLPreviewingController` is not annotated
    /// `@MainActor`, so the entry point stays `nonisolated` and hops once before touching the view.
    nonisolated func preparePreviewOfFile(
        at url: URL,
        completionHandler: @escaping @Sendable (Error?) -> Void
    ) {
        let systemIsDark = SystemAppearance.isDark()
        Task { @MainActor in
            switch await PreviewContentBuilder.build(for: url, systemIsDark: systemIsDark) {
            case .rendered(let render):
                self.load(render, url: url, completionHandler: completionHandler)
            case .systemFallback:
                // Unreachable: this extension only claims the two Markdown UTIs, which always
                // render. Every type that can fall back stays in QuickLookDataExtension, where
                // QLPreviewReply(fileURL:) still hands the file to the system renderer.
                completionHandler(nil)
            }
        }
    }

    // MARK: - Presentation

    @MainActor
    private func load(_ render: PreviewRender, url: URL, completionHandler: @escaping (Error?) -> Void) {
        // The data-based reply sized the window through QLPreviewReply's contentSize. A view-based
        // preview sizes itself, so it asks the same helper, which both front-ends now share.
        let size = PreviewSizing.contentSize(
            lineCount: render.lineCount,
            fontSize: render.fontSize,
            showHeader: render.showHeader
        )
        preferredContentSize = size

        let configuration = WKWebViewConfiguration()
        // Same switch the ⌥Space panel sets. This is the whole point of the split: Quick Look's
        // data-based WebView turns scripting off for the two Markdown UTIs by name.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        view = webView
        self.webView = webView
        self.completion = completionHandler
        webView.loadHTMLString(render.html, baseURL: url.deletingLastPathComponent())
    }
}

// MARK: - WKNavigationDelegate

extension PreviewViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        completion?(nil)
        completion = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("Preview load failed: \(error.localizedDescription, privacy: .public)")
        completion?(error)
        completion = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("Preview load failed before commit: \(error.localizedDescription, privacy: .public)")
        completion?(error)
        completion = nil
    }
}
