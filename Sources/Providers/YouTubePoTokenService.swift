import Foundation
import UIKit
import WebKit

private final class WeakPoScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
final class YouTubePoTokenService: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = YouTubePoTokenService()

    struct SessionTokens: Sendable {
        let poToken: String
        let visitorData: String?
        let capturedAt: Date
    }

    private var cachedSession: SessionTokens?
    private var activeTask: Task<SessionTokens?, Never>?

    private var activeWebView: WKWebView?
    private var activeContinuation: CheckedContinuation<SessionTokens?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var evalTimeoutTask: Task<Void, Never>?
    private var latestVisitorData: String?
    private var lastAttemptAt: Date?

    private override init() {
        super.init()
    }

    func currentCachedToken() -> SessionTokens? {
        guard let session = cachedSession,
              Date().timeIntervalSince(session.capturedAt) < 3 * 3600 else {
            return nil
        }
        return session
    }

    func invalidate() {
        cachedSession = nil
        latestVisitorData = nil
        lastAttemptAt = nil
        activeTask?.cancel()
        activeTask = nil
        finishCapture(with: nil)
        cleanupWebView()
    }

    func getOrMintSessionPoToken(videoID: String) async -> SessionTokens? {
        if let valid = currentCachedToken() {
            return valid
        }
        if UIApplication.shared.applicationState != .active {
            return nil
        }
        if let running = activeTask {
            return await running.value
        }
        if let last = lastAttemptAt, Date().timeIntervalSince(last) < 12.0 {
            return nil
        }

        lastAttemptAt = Date()
        let task = Task<SessionTokens?, Never> { [weak self] in
            guard let self = self else { return nil }
            defer { self.activeTask = nil }
            return await self.runWebKitCapture(videoID: videoID)
        }
        activeTask = task
        return await task.value
    }

    private func runWebKitCapture(videoID: String) async -> SessionTokens? {
        cleanupWebView()

        let hookScript = #"""
        (function() {
            if (window.__lpPoHookInstalled) return;
            window.__lpPoHookInstalled = true;

            function postResult(pot, vd) {
                try {
                    if (pot && pot.length > 20 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.lpPoHook) {
                        window.webkit.messageHandlers.lpPoHook.postMessage({ poToken: pot, visitorData: vd || "" });
                    }
                } catch (_) {}
            }

            function inspectText(text) {
                if (!text || typeof text !== "string") return;
                try {
                    if (text.indexOf("poToken") !== -1) {
                        var obj = JSON.parse(text);
                        var pot = obj && obj.serviceIntegrityDimensions && obj.serviceIntegrityDimensions.poToken;
                        var vd = obj && obj.context && obj.context.client && obj.context.client.visitorData;
                        if (pot) postResult(pot, vd);
                    }
                } catch (_) {}
            }

            var origFetch = window.fetch;
            window.fetch = function(input, init) {
                try {
                    if (init && typeof init.body === "string") {
                        inspectText(init.body);
                    }
                } catch (_) {}
                return origFetch.apply(this, arguments);
            };

            var origOpen = XMLHttpRequest.prototype.open;
            var origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(method, url) {
                this.__lpUrl = url || "";
                return origOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function(body) {
                try {
                    if (typeof body === "string") {
                        inspectText(body);
                    }
                } catch (_) {}
                return origSend.apply(this, arguments);
            };
        })();
        """#

        let contentController = WKUserContentController()
        let userScript = WKUserScript(source: hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        contentController.addUserScript(userScript)
        contentController.add(WeakPoScriptMessageProxy(self), name: "lpPoHook")

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first {
            window.addSubview(webView)
        }
        self.activeWebView = webView

        let result: SessionTokens? = await withCheckedContinuation { cont in
            self.activeContinuation = cont

            var comps = URLComponents(string: "https://m.youtube.com/watch")
            comps?.queryItems = [URLQueryItem(name: "v", value: videoID)]
            let trimmedID = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedID.isEmpty, let url = comps?.url {
                webView.load(URLRequest(url: url, timeoutInterval: 10))
            } else {
                self.finishCapture(with: nil)
                return
            }

            timeoutTask?.cancel()
            evalTimeoutTask?.cancel()
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_500_000_000)
                guard !Task.isCancelled,
                      let self = self,
                      self.activeContinuation != nil,
                      let wv = self.activeWebView else { return }
                let hardStop = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled,
                          let self = self,
                          self.activeContinuation != nil else { return }
                    self.finishCapture(with: nil)
                }
                self.evalTimeoutTask = hardStop
                await self.pollResourcesFallback(webView: wv)
                hardStop.cancel()
                if self.evalTimeoutTask == hardStop {
                    self.evalTimeoutTask = nil
                }
                if self.activeContinuation != nil {
                    self.finishCapture(with: nil)
                }
            }
        }

        if let session = result {
            self.cachedSession = session
        }
        cleanupWebView()
        return result
    }

    private func pollResourcesFallback(webView: WKWebView) async {
        let js = #"""
        (function() {
            try {
                var entries = performance.getEntriesByType('resource') || [];
                for (var i = entries.length - 1; i >= 0; i--) {
                    var u = entries[i].name || '';
                    if (u.indexOf('googlevideo.com/videoplayback') !== -1 && u.indexOf('pot=') !== -1) {
                        var m = u.match(/[?&]pot=([^&]+)/);
                        if (m && m[1]) return decodeURIComponent(m[1]);
                    }
                }
            } catch (_) {}
            return '';
        })();
        """#
        if let pot = try? await webView.evaluateJavaScript(js) as? String, pot.count > 20 {
            guard activeContinuation != nil else { return }
            let session = SessionTokens(poToken: pot, visitorData: latestVisitorData, capturedAt: Date())
            finishCapture(with: session)
        }
    }

    private func isTrustedYouTubeHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "youtube.com" || h.hasSuffix(".youtube.com") || h == "youtu.be"
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "lpPoHook",
              let dict = message.body as? [String: Any],
              let pot = dict["poToken"] as? String,
              pot.count > 20 else {
            return
        }
        let messageWebView = message.webView
        let messageHost = message.frameInfo.request.url?.host
        let vd = (dict["visitorData"] as? String)?.isEmpty == false ? (dict["visitorData"] as? String) : nil
        Task { @MainActor [weak self] in
            guard let self = self,
                  messageWebView === self.activeWebView,
                  self.isTrustedYouTubeHost(messageHost) else { return }
            if let vd = vd { self.latestVisitorData = vd }
            let session = SessionTokens(poToken: pot, visitorData: vd ?? self.latestVisitorData, capturedAt: Date())
            self.finishCapture(with: session)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        Task { @MainActor [weak self] in
            guard let self = self, webView === self.activeWebView else { return }
            self.finishCapture(with: nil)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        Task { @MainActor [weak self] in
            guard let self = self, webView === self.activeWebView else { return }
            self.finishCapture(with: nil)
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor [weak self] in
            guard let self = self, webView === self.activeWebView else { return }
            self.finishCapture(with: nil)
        }
    }

    private func finishCapture(with session: SessionTokens?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        evalTimeoutTask?.cancel()
        evalTimeoutTask = nil
        guard let cont = activeContinuation else { return }
        activeContinuation = nil
        cont.resume(returning: session)
    }

    private func cleanupWebView() {
        timeoutTask?.cancel()
        timeoutTask = nil
        evalTimeoutTask?.cancel()
        evalTimeoutTask = nil
        if let webView = activeWebView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "lpPoHook")
            webView.removeFromSuperview()
            activeWebView = nil
        }
    }
}
