import SafariServices
import SwiftUI
import UIKit
import WebKit

struct DashboardWebView: UIViewRepresentable {
    let command: WebCommand?
    let currentEndpointURL: URL?
    let onLoadingChange: (Bool) -> Void
    let onProgressChange: (Double) -> Void
    let onCanGoBackChange: (Bool) -> Void
    let onTitleChange: (String) -> Void
    let onOpenExternalURL: (URL) -> Void
    let onNavigationError: (String) -> Void
    let onPullToRefresh: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(
            context.coordinator,
            action: #selector(Coordinator.handleRefresh(_:)),
            for: .valueChanged
        )
        webView.scrollView.refreshControl = refreshControl

        context.coordinator.attach(to: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard let command, command != context.coordinator.lastExecutedCommand else { return }
        context.coordinator.lastExecutedCommand = command

        switch command {
        case .loadURL(let url, _):
            var request = URLRequest(url: url)
            request.cachePolicy = .useProtocolCachePolicy
            request.timeoutInterval = 15
            webView.load(request)
        case .loadHTML(let html, let baseURL, _):
            webView.loadHTMLString(html, baseURL: baseURL)
        case .reload:
            if webView.url != nil {
                webView.reload()
            } else if let fallback = currentEndpointURL {
                webView.load(URLRequest(url: fallback))
            }
        case .goBack:
            if webView.canGoBack {
                webView.goBack()
            }
        }
    }

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        var parent: DashboardWebView
        var lastExecutedCommand: WebCommand?
        private weak var webView: WKWebView?
        private var observations: [NSKeyValueObservation] = []

        init(parent: DashboardWebView) {
            self.parent = parent
        }

        func attach(to webView: WKWebView) {
            self.webView = webView
            observations = [
                webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                    let loading = view.isLoading
                    DispatchQueue.main.async {
                        self?.parent.onLoadingChange(loading)
                        if !loading {
                            view.scrollView.refreshControl?.endRefreshing()
                        }
                    }
                },
                webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                    let progress = view.estimatedProgress
                    DispatchQueue.main.async {
                        self?.parent.onProgressChange(progress)
                    }
                },
                webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                    let canGoBack = view.canGoBack
                    DispatchQueue.main.async {
                        self?.parent.onCanGoBackChange(canGoBack)
                    }
                },
                webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                    let title = view.title ?? ""
                    DispatchQueue.main.async {
                        self?.parent.onTitleChange(title)
                    }
                },
            ]
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            parent.onPullToRefresh()
        }

        // MARK: - WKUIDelegate (`target="_blank"` app cards)

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onOpenExternalURL(url)
                }
            }
            return nil
        }

        // MARK: - WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "about" || scheme == "data" || scheme == "blob" {
                decisionHandler(.allow)
                return
            }

            guard scheme == "http" || scheme == "https" else {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onOpenExternalURL(url)
                }
                decisionHandler(.cancel)
                return
            }

            // Route cross-origin link clicks (e.g. app cards pointing at other ports/hosts)
            // out to Safari so the dashboard stays intact inside the WebView.
            if navigationAction.navigationType == .linkActivated,
               let baseURL = parent.currentEndpointURL,
               !EndpointURLNormalizer.isSameOrigin(url, baseURL) {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onOpenExternalURL(url)
                }
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response as? HTTPURLResponse,
               http.statusCode >= 500 {
                let reason = URLSessionDashboardProber.describeHTTPStatus(http.statusCode)
                DispatchQueue.main.async { [weak self] in
                    webView.scrollView.refreshControl?.endRefreshing()
                    self?.parent.onNavigationError(reason)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleError(error, in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleError(error, in: webView)
        }

        private func handleError(_ error: Error, in webView: WKWebView) {
            let nsError = error as NSError
            // Ignore intentional cancellations and WebKit frame load interruptions (e.g., redirected to Safari).
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            let message = URLSessionDashboardProber.describeError(error)
            DispatchQueue.main.async { [weak self] in
                webView.scrollView.refreshControl?.endRefreshing()
                self?.parent.onNavigationError(message)
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
