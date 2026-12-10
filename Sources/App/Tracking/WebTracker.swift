import AppKit
import WebKit
import os

private let logger = Logger(subsystem: logSubsystem, category: "WebTracker")

/// Runs the tracking page (web/) in a WKWebView, and hands each solver result to
/// `onResult`. The same page doubles as the camera view (`setVisible`): the camera image
/// with the detected landmarks drawn over it.
///
/// The page must count as visible: in a web view without a window, or in a window off
/// screen, WebKit never resolves getUserMedia and throttles timers. So while hidden the
/// web view sits in a window that is on screen but fully transparent and click-through,
/// and closing the camera view only turns the window back into that.
@MainActor
final class WebTracker: NSObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    private let webView: WKWebView
    private let window: NSWindow
    private static let hiddenSize = NSSize(width: 160, height: 120)
    private var lastEpoch = 0
    private var loaded = false
    private var wantsRunning = false
    private var isVisible = false
    private var hudClock = CameraHUDClock()
    /// Called when the camera view's close button hides it.
    var onHide: (() -> Void)?
    var onDelegate: ((String) -> Void)?
    /// Called with the page's message when tracking fails: the camera does not open or
    /// goes away, or the worker fails to start or to read a frame.
    var onError: ((String) -> Void)?
    /// The camera to track, by name; empty picks the first camera other than Vutusi Camera.
    var cameraName = "" {
        didSet { if loaded { sendCameraName() } }
    }
    private let onResult: (TrackingEnvelope, Double) -> Void

    init(onResult: @escaping (TrackingEnvelope, Double) -> Void) {
        self.onResult = onResult
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(BundleSchemeHandler(), forURLScheme: "vutusi")
        let frame = NSRect(origin: .zero, size: Self.hiddenSize)
        webView = WKWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()

        configuration.userContentController.add(self, name: "tracking")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        #if DEBUG
        webView.isInspectable = true
        #endif

        window.contentView = webView
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = "Vutusi Tracking"
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hideWindow()
        window.orderFrontRegardless()
        // A display that is unplugged or rearranged can leave the window off every screen,
        // where the page no longer counts as visible.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.placeWindow()
            }
        }

        webView.load(URLRequest(url: URL(string: "vutusi://app/index.html")!))
    }

    /// Starts or stops the camera and tracking; the camera is released while stopped.
    func setRunning(_ running: Bool) {
        wantsRunning = running
        guard loaded else { return }
        webView.evaluateJavaScript(running ? "vutusi.start(\(lastEpoch))" : "vutusi.stop()")
    }

    /// Shows or hides the camera view, a window the user can move, resize and close.
    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible {
            window.styleMask = [.titled, .closable, .resizable]
            window.alphaValue = 1
            window.ignoresMouseEvents = false
            window.level = .floating
            window.setContentSize(NSSize(width: 640, height: 480))
            window.center()
        } else {
            // A borderless window cannot become key, yet one that already is stays key, and
            // keystrokes would go to the invisible page.
            if window.isKeyWindow {
                NSApp.windows.first { $0 !== window && $0.isVisible && $0.canBecomeKey }?.makeKey()
            }
            hideWindow()
        }
        sendOverlay()
    }

    func updateHUD(_ engine: PackedEngine?, at now: Double) {
        guard loaded, wantsRunning, hudClock.shouldSend(at: now, visible: isVisible) else { return }
        webView.callAsyncJavaScript("vutusi.setBlendshapes(values)",
            arguments: ["values": engine?.filteredBlendshapes ?? [:]], in: nil, in: .page)
    }

    private func hideWindow() {
        window.styleMask = [.borderless]
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.setContentSize(Self.hiddenSize)
        placeWindow()
    }

    private func placeWindow() {
        window.setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
    }

    private func sendOverlay() {
        guard loaded else { return }
        webView.evaluateJavaScript("vutusi.setOverlay(\(isVisible))")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        setVisible(false)
        onHide?()
        return false
    }

    private func sendCameraName() {
        webView.callAsyncJavaScript(
            "await vutusi.setCamera(name)", arguments: ["name": cameraName], in: nil, in: .page)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let received = TrackingEnvelope.now
        guard let body = message.body as? String, let data = body.data(using: .utf8) else { return }
        guard let message = try? JSONDecoder().decode(Message.self, from: data) else {
            logger.error("undecodable message: \(body.prefix(200), privacy: .public)")
            return
        }
        switch message.type {
        case "result":
            guard let envelope = message.envelope else {
                logger.error("invalid tracking envelope")
                return
            }
            lastEpoch = max(lastEpoch, envelope.epoch)
            onResult(envelope, received)
        case "ready":
            if let delegate = message.delegate {
                onDelegate?(delegate)
                logger.info("tracking delegate \(delegate, privacy: .public): \(message.reason ?? "ready", privacy: .public)")
            }
        case "loaded":
            loaded = true
            sendCameraName()
            sendOverlay()
            setRunning(wantsRunning)
        case "error":
            logger.error("page: \(message.message ?? body, privacy: .public)")
            onError?(message.message ?? "unknown error")
        default:
            logger.info("page: \(body, privacy: .public)")
        }
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        // Only the bundled page runs here, so it may use the camera the app was granted.
        decisionHandler(origin.protocol == "vutusi" ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        logger.error("web content process terminated; reloading")
        loaded = false
        webView.reload()
    }

    /// Every message the page posts; fields beyond `type` depend on it.
    private struct Message: Decodable {
        var type: String
        var message: String?
        var delegate: String?
        var reason: String?
        var envelope: TrackingEnvelope?
    }
}

/// Serves the app bundle's `web` folder as vutusi://app/…, which WebKit treats as a
/// secure context (getUserMedia works) and which loads WASM and models with fetch,
/// unlike file://.
private final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root = Bundle.main.resourceURL!.appendingPathComponent("web").standardizedFileURL

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = root.appendingPathComponent(task.request.url!.path).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: url) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = switch url.pathExtension {
        case "html": "text/html"
        case "js", "mjs": "text/javascript"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
        task.didReceive(HTTPURLResponse(
            url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
