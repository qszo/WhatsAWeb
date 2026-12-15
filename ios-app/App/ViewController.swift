import UIKit
import WebKit
import Security

/// Starts the bundled Node.js server inside the app, waits until it answers on 127.0.0.1,
/// then shows the chat page in a full-screen web view.
final class ViewController: UIViewController, WKNavigationDelegate {

    private let port = 38210
    private let token = ViewController.makeToken()   // new random password for every launch
    private var webView: WKWebView!
    private var webBottom: NSLayoutConstraint!
    private let statusLabel = UILabel()
    private var attempts = 0

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.027, green: 0.369, blue: 0.329, alpha: 1)

        setUpWebView()
        setUpStatusLabel()
        observeKeyboard()
        startServer()
        waitForServer()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    // MARK: - UI

    private func setUpWebView() {
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.isHidden = true
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.925, green: 0.898, blue: 0.867, alpha: 1)
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        webBottom = webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webBottom
        ])
    }

    private func setUpStatusLabel() {
        statusLabel.text = "Starting\u{2026}"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = UIFont.systemFont(ofSize: 17)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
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
        let authDir = support.appendingPathComponent("wa-auth").path   // WhatsApp login session lives here

        guard let script = Bundle.main.path(forResource: "server", ofType: "js", inDirectory: "nodejs-project") else {
            statusLabel.text = "Missing nodejs-project/server.js in the app bundle.\nRun scripts/prepare.sh, then rebuild."
            return
        }

        NodeRunner.startEngine(withArguments: ["node", script], environment: [
            "APP_PASSWORD": token,
            "HOST": "127.0.0.1",
            "PORT": String(port),
            "AUTH_DIR": authDir,
            "NODE_ENV": "production"
        ])
    }

    private func waitForServer() {
        attempts += 1
        guard attempts <= 80 else {
            statusLabel.text = "The built-in server did not start.\nQuit the app and open it again."
            return
        }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/status")!)
        request.timeoutInterval = 2
        request.setValue(token, forHTTPHeaderField: "X-Auth")
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    self.showChat()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waitForServer() }
                }
            }
        }.resume()
    }

    private func showChat() {
        statusLabel.isHidden = true
        webView.isHidden = false
        // The token goes in the URL fragment (never sent over the network); the page reads it and signs in.
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/#t=\(token)")!))
    }

    // MARK: - WKNavigationDelegate

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showChat()
    }

    // MARK: - Helpers

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
