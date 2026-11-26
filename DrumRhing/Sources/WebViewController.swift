import UIKit
import WebKit

final class WebViewController: UIViewController {
    static let backgroundColor = UIColor(red: 10 / 255, green: 10 / 255, blue: 18 / 255, alpha: 1)

    private var webView: WKWebView!
    private let midi = MIDIInputBridge()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func loadView() {
        let root = Bundle.main.url(forResource: "www", withExtension: nil)!

        let contentController = WKUserContentController()
        contentController.addUserScript(WKUserScript(source: NativeBridgeScript.source,
                                                     injectionTime: .atDocumentStart,
                                                     forMainFrameOnly: true))
        let handler = ScriptHandlerProxy(self)
        contentController.addScriptMessageHandler(handler, contentWorld: .page, name: "rhingSave")
        contentController.addScriptMessageHandler(handler, contentWorld: .page, name: "rhingMIDI")

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.setURLSchemeHandler(LocalSchemeHandler(root: root), forURLScheme: LocalSchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = Self.backgroundColor
        webView.scrollView.backgroundColor = Self.backgroundColor
        webView.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        self.webView = webView

        let container = UIView()
        container.backgroundColor = Self.backgroundColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        midi.onDevicesChanged = { [weak self] devices in
            self?.callJS("window.__rhingMIDI && window.__rhingMIDI.setInputs(\(Self.json(devices)))")
        }
        midi.onMessage = { [weak self] id, bytes in
            let list = bytes.map(String.init).joined(separator: ",")
            self?.callJS("window.__rhingMIDI && window.__rhingMIDI.message('\(id)',[\(list)])")
        }

        webView.load(URLRequest(url: LocalSchemeHandler.startURL))
    }

    private func callJS(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private static func json(_ devices: [MIDIInputBridge.Device]) -> String {
        let list = devices.map { ["id": $0.id, "name": $0.name, "manufacturer": $0.manufacturer] }
        guard let data = try? JSONSerialization.data(withJSONObject: list),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    // MARK: - Native bridge messages

    fileprivate func handle(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        switch message.name {
        case "rhingSave":
            guard let body = message.body as? [String: Any],
                  let name = body["name"] as? String,
                  let b64 = body["b64"] as? String,
                  let data = Data(base64Encoded: b64) else {
                reply(["ok": false, "error": "Bad export data"], nil)
                return
            }
            saveAndShare(data: data, suggestedName: name, reply: reply)

        case "rhingMIDI":
            midi.start()
            let devices = midi.currentDevices().map { ["id": $0.id, "name": $0.name, "manufacturer": $0.manufacturer] }
            reply(devices, nil)

        default:
            reply(nil, "Unknown message")
        }
    }

    /// Writes the export into the app's Documents folder (visible in the Files app
    /// under "Drum Rhing"), then offers the share sheet for AirDrop / Save to Files / etc.
    private func saveAndShare(data: Data, suggestedName: String, reply: @escaping (Any?, String?) -> Void) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var cleanName = suggestedName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.isEmpty { cleanName = "drum-rhing-export" }

        var target = docs.appendingPathComponent(cleanName)
        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var counter = 2
        while fm.fileExists(atPath: target.path) {
            let next = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            target = docs.appendingPathComponent(next)
            counter += 1
        }

        do {
            try data.write(to: target, options: .atomic)
        } catch {
            reply(["ok": false, "error": error.localizedDescription], nil)
            return
        }

        let savedPath = "Files › Drum Rhing › \(target.lastPathComponent)"
        let sheet = UIActivityViewController(activityItems: [target], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in
            reply(["ok": true, "path": savedPath], nil)
        }
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        topPresenter().present(sheet, animated: true)
    }

    private func topPresenter() -> UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        return top
    }
}

// MARK: - WKUIDelegate (mic permission + JS dialogs)

extension WebViewController: WKUIDelegate {
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // iOS itself still asks once for microphone access (NSMicrophoneUsageDescription);
        // this just avoids a second, web-style prompt every launch.
        decisionHandler(origin.protocol == LocalSchemeHandler.scheme ? .grant : .prompt)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        topPresenter().present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        topPresenter().present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        topPresenter().present(alert, animated: true)
    }
}

// MARK: - WKNavigationDelegate (keep the app inside, send real web links to Safari)

extension WebViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            // Exports go through the native save bridge; never navigate away to a raw file.
            decisionHandler(.cancel); return
        }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow); return
        }
        switch scheme {
        case LocalSchemeHandler.scheme, "blob", "data", "about":
            decisionHandler(.allow)
        default:
            if navigationAction.targetFrame?.isMainFrame ?? true {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS can kill the web process under memory pressure; come back instead of showing a blank screen.
        webView.reload()
    }
}

// MARK: - Weak proxy so the content controller doesn't retain the view controller

private final class ScriptHandlerProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: WebViewController?
    init(_ owner: WebViewController) { self.owner = owner }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner = owner else { replyHandler(nil, "App closing"); return }
        owner.handle(message, reply: replyHandler)
    }
}
