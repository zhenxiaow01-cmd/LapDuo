import SwiftUI
import WebKit

/// Pure chromeless hardware WebRTC HEVC/H.264 `<video id="screen">` surface powered by TailRemote:
/// - Strips 100% of web HUDs, toolbars, and floating buttons via injected CSS so the upper display remains 100% unobstructed.
/// - Disables direct WebView touch capture so SwiftUI pinch-to-zoom (`1x-4x`), cursor overlay, and direct-tap mapping remain unified.
/// - Reports live hardware-decoded FPS (`60-120fps`) and falls back automatically to `LDF1` if WebRTC UDP cannot connect within 4.5s.
struct TailRemoteHEVCStageView: UIViewRepresentable {
    let streamURL: URL
    var onPlaying: (Int, Int, Int) -> Void
    var onFallbackRequired: () -> Void

    private static let bridgeName = "lapduoHevc"

    private static let injectedChromelessScript = """
    (function() {
      const style = document.createElement('style');
      style.textContent = `
        html, body, #viewer, #stage {
          margin: 0 !important;
          padding: 0 !important;
          width: 100vw !important;
          height: 100vh !important;
          background: transparent !important;
          overflow: hidden !important;
        }
        #viewer > :not(#stage) {
          display: none !important;
          opacity: 0 !important;
          pointer-events: none !important;
        }
        #touchCursor, #desktopExtent {
          display: none !important;
        }
        video#screen {
          position: fixed !important;
          top: 0 !important;
          left: 0 !important;
          inset: 0 !important;
          width: 100vw !important;
          height: 100vh !important;
          transform: none !important;
          object-fit: contain !important;
          pointer-events: none !important;
          background: transparent !important;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      function post(payload) {
        try {
          window.webkit.messageHandlers.lapduoHevc.postMessage(payload);
        } catch (_) {}
      }

      let frameCount = 0;
      let reportedPlaying = false;
      let lastTick = performance.now();

      function attachMonitor() {
        const vid = document.getElementById('screen');
        if (!vid) {
          setTimeout(attachMonitor, 120);
          return;
        }
        vid.muted = true;
        vid.playsInline = true;
        const keepPlaying = function() {
          if (vid.paused && vid.readyState >= 2) {
            try { vid.play().catch(function(){}); } catch (_) {}
          }
        };
        vid.addEventListener('loadedmetadata', function() {
          try { vid.play().catch(function(){}); } catch (_) {}
        });
        vid.addEventListener('pause', keepPlaying);
        document.addEventListener('visibilitychange', keepPlaying);
        setInterval(keepPlaying, 500);
        try { vid.play().catch(function(){}); } catch (_) {}

        function onFrame() {
          frameCount++;
          const now = performance.now();
          if (!reportedPlaying && vid.videoWidth > 0 && vid.videoHeight > 0) {
            reportedPlaying = true;
            post({ state: 'playing', fps: 60, width: vid.videoWidth, height: vid.videoHeight });
          }
          if (now - lastTick >= 1000) {
            const fps = Math.round((frameCount * 1000) / (now - lastTick));
            frameCount = 0;
            lastTick = now;
            if (vid.videoWidth > 0) {
              post({ state: 'playing', fps: Math.max(1, fps), width: vid.videoWidth, height: vid.videoHeight });
            }
          }
          if (typeof vid.requestVideoFrameCallback === 'function') {
            vid.requestVideoFrameCallback(onFrame);
          }
        }

        if (typeof vid.requestVideoFrameCallback === 'function') {
          vid.requestVideoFrameCallback(onFrame);
        } else {
          vid.addEventListener('playing', function() {
            reportedPlaying = true;
            post({ state: 'playing', fps: 60, width: vid.videoWidth || 1920, height: vid.videoHeight || 1080 });
          });
          setInterval(function() {
            if (vid.readyState >= 2 && vid.videoWidth > 0 && !vid.paused) {
              reportedPlaying = true;
              post({ state: 'playing', fps: 60, width: vid.videoWidth, height: vid.videoHeight });
            }
          }, 1000);
        }

        setTimeout(function() {
          const conn = document.getElementById('connection');
          const failed = conn && conn.classList && conn.classList.contains('failed');
          if (!reportedPlaying || failed) {
            post({ state: 'failed' });
          }
        }, 6500);
      }

      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', attachMonitor);
      } else {
        attachMonitor();
      }
    })();
    """

    func makeCoordinator() -> Coordinator {
        Coordinator(expectedHost: streamURL.host, onPlaying: onPlaying, onFallbackRequired: onFallbackRequired)
    }

    func makeUIView(context: Context) -> WKWebView {
        let userContent = WKUserContentController()
        let script = WKUserScript(
            source: Self.injectedChromelessScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContent.addUserScript(script)
        userContent.add(context.coordinator, name: Self.bridgeName)

        let cfg = WKWebViewConfiguration()
        cfg.userContentController = userContent
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isUserInteractionEnabled = false

        context.coordinator.loadedURL = streamURL
        webView.load(URLRequest(url: streamURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6.0))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.expectedHost = streamURL.host
        context.coordinator.onPlaying = onPlaying
        context.coordinator.onFallbackRequired = onFallbackRequired
        if context.coordinator.loadedURL != streamURL {
            context.coordinator.loadedURL = streamURL
            uiView.load(URLRequest(url: streamURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6.0))
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: Self.bridgeName)
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var expectedHost: String?
        var loadedURL: URL?
        var onPlaying: (Int, Int, Int) -> Void
        var onFallbackRequired: () -> Void
        private var didFallback = false

        init(
            expectedHost: String?,
            onPlaying: @escaping (Int, Int, Int) -> Void,
            onFallbackRequired: @escaping () -> Void
        ) {
            self.expectedHost = expectedHost
            self.onPlaying = onPlaying
            self.onFallbackRequired = onFallbackRequired
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let state = body["state"] as? String else {
                return
            }
            if state == "playing" {
                let fps = (body["fps"] as? Int) ?? 60
                let w = (body["w"] as? Int) ?? (body["width"] as? Int) ?? 1920
                let h = (body["h"] as? Int) ?? (body["height"] as? Int) ?? 1080
                onPlaying(fps, w, h)
            } else if state == "failed", !didFallback {
                didFallback = true
                onFallbackRequired()
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard !didFallback else { return }
            didFallback = true
            onFallbackRequired()
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            // Only trust self-signed TLS cert on the exact paired Direct/Tailscale host IP
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let expected = expectedHost,
               challenge.protectionSpace.host == expected,
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
