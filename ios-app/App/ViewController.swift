import UIKit
import WebKit
import Security

/// Starts the bundled Node.js server inside the app, waits until it answers on 127.0.0.1,
/// then shows the chat page in a full-screen web view.
/// Designed to surface every failure on-screen instead of a white screen crash.
final class ViewController: UIViewController, WKNavigationDelegate {

    private let port = 38210
    private let token = ViewController.makeToken()
    private var webView: WKWebView!
    private var webBottom: NSLayoutConstraint!
    private let statusLabel = UILabel()
    private let detailLabel = UILabel()
    private var attempts = 0
    private var logPath: String = ""
    private var serverStarted = false

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.027, green: 0.369, blue: 0.329, alpha: 1)

        setUpWebView()
        setUpStatusLabels()
        observeKeyboard()

        // Give the run loop a tick so the green screen + "Starting…" is painted
        // before we spin up Node (which can take several seconds or die).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.startServer()
            self?.waitForServer()
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    // MARK: - UI

    private func setUpWebView() {
        let config = WKWebViewConfiguration()
        // Prevent the web content process from being killed aggressively on low-memory devices.
        if #available(iOS 14.0, *) {
            config.defaultWebpagePreferences.allowsContentJavaScript = true
        }
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.isHidden = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.925, green: 0.898, blue: 0.867, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        // Use layout margins / safe area carefully so iOS 13–14 all work.
        let topAnchor: NSLayoutYAxisAnchor
        if #available(iOS 11.0, *) {
            topAnchor = view.safeAreaLayoutGuide.topAnchor
        } else {
            topAnchor = topLayoutGuide.bottomAnchor
        }

        webBottom = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webBottom
        ])
    }

    private func setUpStatusLabels() {
        statusLabel.text = "Starting…"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = UIFont.systemFont(ofSize: 18, weight: .medium)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        detailLabel.text = "Preparing built-in server"
        detailLabel.textColor = UIColor(white: 1, alpha: 0.75)
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        detailLabel.font = UIFont.systemFont(ofSize: 14)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            detailLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
            detailLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            detailLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }

    private func setStatus(_ title: String, detail: String) {
        statusLabel.isHidden = false
        detailLabel.isHidden = false
        statusLabel.text = title
        detailLabel.text = detail
    }

    // Shrink the web view when the keyboard is up so the message box stays visible.
    private func observeKeyboard() {
        NotificationCenter.default.addObserver(self,
            selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = max(0, view.bounds.maxY - view.convert(frame, from: nil).minY)
        webBottom.constant = -overlap
        view.layoutIfNeeded()
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        webBottom.constant = 0
        view.layoutIfNeeded()
    }

    // MARK: - Node server

    private func startServer() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)

        let authDir = support.appendingPathComponent("wa-auth").path
        logPath = support.appendingPathComponent("node.log").path

        // Clean previous log so we always see the current run.
        try? fm.removeItem(atPath: logPath)

        guard let script = Bundle.main.path(forResource: "server", ofType: "js", inDirectory: "nodejs-project") else {
            setStatus("Missing server files",
                      detail: "nodejs-project/server.js is not in the app bundle.\nRebuild with scripts/prepare.sh")
            return
        }

        setStatus("Starting…", detail: "Launching Node.js (this can take 5–15 s)")

        NodeRunner.startEngine(withArguments: ["node", script], environment: [
            "APP_PASSWORD": token,
            "HOST": "127.0.0.1",
            "PORT": String(port),
            "AUTH_DIR": authDir,
            "NODE_ENV": "production",
            "NODE_LOG_PATH": logPath,
            // Extra safety for libraries that still probe fetch
            "NODE_NO_WARNINGS": "1"
        ])
        serverStarted = true
    }

    private func waitForServer() {
        attempts += 1

        // ~40 seconds total (80 × 0.5 s)
        if attempts > 80 {
            let logTail = readLogTail(maxBytes: 1200)
            var detail = "The built-in Node server never answered on port \(port)."
            if !logTail.isEmpty {
                detail += "\n\nLast log lines:\n" + logTail
            } else {
                detail += "\n\nNo log was written. The Node process likely crashed immediately (common cause: WASM / experimental fetch on iOS)."
            }
            detail += "\n\nLog file (Filza):\n" + logPath
            setStatus("Server failed to start", detail: detail)
            return
        }

        // Update the progress text occasionally so the user knows it is still trying.
        if attempts % 6 == 0 {
            setStatus("Starting…", detail: "Waiting for local server… (\(attempts / 2)s)")
        }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/status")!)
        request.timeoutInterval = 1.5
        request.setValue(token, forHTTPHeaderField: "X-Auth")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    self.showChat()
                    return
                }
                // Keep polling. If the process died, the poll will eventually time out
                // and we will surface the log.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.waitForServer()
                }
            }
        }.resume()
    }

    private func showChat() {
        statusLabel.isHidden = true
        detailLabel.isHidden = true
        webView.isHidden = false
        // Token in the URL fragment; the page reads it and uses it as X-Auth.
        let url = URL(string: "http://127.0.0.1:\(port)/#t=\(token)")!
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
    }

    // MARK: - WKNavigationDelegate

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Web content process died (memory pressure etc.). Reload.
        setStatus("Reloading…", detail: "Web content process was terminated")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.showChat()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        setStatus("Page load failed", detail: error.localizedDescription)
    }

    // MARK: - Helpers

    private func readLogTail(maxBytes: Int) -> String {
        guard !logPath.isEmpty, FileManager.default.fileExists(atPath: logPath) else { return "" }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)) else { return "" }
        let slice: Data
        if data.count > maxBytes {
            slice = data.suffix(maxBytes)
        } else {
            slice = data
        }
        return String(data: slice, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
