import UIKit
import WebKit

// 프레임 작화대: 번들 안의 웹 화면을 띄우고, 작품을 앱 폴더의 파일로 저장한다.

// MARK: - 앱 폴더 (파일 앱 > 나의 iPad > 프레임 작화대)

struct StoreError: Error {}

actor Store {
    private let fm = FileManager.default
    private let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var works: URL { root.appendingPathComponent("작품", isDirectory: true) }
    private var exports: URL { root.appendingPathComponent("내보내기", isDirectory: true) }

    func prepare() {
        try? fm.createDirectory(at: works, withIntermediateDirectories: true)
        try? fm.createDirectory(at: exports, withIntermediateDirectories: true)
    }

    /// 파일 이름에 쓸 수 없는 글자를 뺀다. 폴더 밖으로 나가는 경로도 여기서 막힌다.
    private func clean(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var text = name.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        while text.hasPrefix(".") { text.removeFirst() }
        text = String(text.prefix(60)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "이름 없음" : text
    }

    private func work(_ stem: String) -> URL {
        works.appendingPathComponent(stem + ".json")
    }

    /// 같은 이름이 있으면 뒤에 번호를 붙인다.
    private func free(_ stem: String, _ ext: String, in folder: URL) -> String {
        var result = stem
        var number = 2
        while fm.fileExists(atPath: folder.appendingPathComponent("\(result).\(ext)").path) {
            result = "\(stem) \(number)"
            number += 1
        }
        return result
    }

    func save(file: String, name: String, data: String) throws -> String {
        prepare()
        let wanted = clean(name)
        var stem = file.isEmpty ? "" : clean(file)
        if stem.isEmpty || !fm.fileExists(atPath: work(stem).path) {
            stem = free(wanted, "json", in: works)
        } else {
            let numbered = stem.hasPrefix(wanted + " ") && Int(stem.dropFirst(wanted.count + 1)) != nil
            if stem != wanted && !numbered {
                let renamed = free(wanted, "json", in: works)
                try fm.moveItem(at: work(stem), to: work(renamed))
                stem = renamed
            }
        }
        // 임시 파일에 다 쓴 뒤 바꿔치기해서, 도중에 꺼져도 이전 저장본이 남는다.
        try Data(data.utf8).write(to: work(stem), options: .atomic)
        return stem
    }

    func load(file: String) throws -> String {
        try String(contentsOf: work(clean(file)), encoding: .utf8)
    }

    func delete(file: String) throws {
        try fm.removeItem(at: work(clean(file)))
    }

    func list() throws -> [(String, Double)] {
        prepare()
        let key = URLResourceKey.contentModificationDateKey
        return try fm.contentsOfDirectory(at: works, includingPropertiesForKeys: [key], options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [key]))?.contentModificationDate ?? .distantPast
                return (url.deletingPathExtension().lastPathComponent, date.timeIntervalSince1970 * 1000)
            }
            .sorted { $0.1 > $1.1 }
    }

    func export(name: String, base64: String) throws -> String {
        prepare()
        guard let data = Data(base64Encoded: base64) else { throw StoreError() }
        let full = clean(name) as NSString
        let ext = (name as NSString).pathExtension
        guard ["gif", "png", "mp4", "webm", "json"].contains(ext) else { throw StoreError() }
        let stem = full.pathExtension == ext ? full.deletingPathExtension : full as String
        let result = free(stem, ext, in: exports) + "." + ext
        try data.write(to: exports.appendingPathComponent(result), options: .atomic)
        return result
    }

    func exported(_ file: String) -> URL {
        exports.appendingPathComponent((file as NSString).lastPathComponent)
    }
}

// MARK: - 번들 파일을 app:// 주소로 내준다

final class BundleFiles: NSObject, WKURLSchemeHandler {
    private let types = ["index.html": "text/html; charset=utf-8", "gifenc.js": "text/javascript; charset=utf-8"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let type = types[url.lastPathComponent],
              let file = Bundle.main.resourceURL?.appendingPathComponent("www/" + url.lastPathComponent),
              let data = try? Data(contentsOf: file),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - 화면

final class MainController: UIViewController, WKScriptMessageHandlerWithReply, WKNavigationDelegate, UIPencilInteractionDelegate {
    private let store = Store()
    private var web: WKWebView!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.165, green: 0.169, blue: 0.176, alpha: 1)
                : UIColor(red: 0.957, green: 0.957, blue: 0.949, alpha: 1)
        }

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(BundleFiles(), forURLScheme: "app")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "store")
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsLinkPreview = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: safe.topAnchor),
            web.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
        ])

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)

        Task {
            await store.prepare()
            open()
        }
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    private func open() {
        web.load(URLRequest(url: URL(string: "app://local/index.html")!))
    }

    /// 앱이 뒤로 갈 때 남은 변경을 바로 저장한다.
    func flush() {
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        let finish = {
            if id != .invalid { app.endBackgroundTask(id) }
            id = .invalid
        }
        id = app.beginBackgroundTask(expirationHandler: finish)
        web.callAsyncJavaScript("await window.flushSave?.(); return true", arguments: [:], in: nil, in: .page) { _ in finish() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { open() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(["app", "blob", "about"].contains(action.request.url?.scheme ?? "") ? .allow : .cancel)
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        web.evaluateJavaScript("window.pencilTap?.()", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else { return (nil, "bad request") }
        let text = { (key: String) in body[key] as? String ?? "" }
        do {
            switch op {
            case "save":
                return (try await store.save(file: text("file"), name: text("name"), data: text("data")), nil)
            case "load":
                return (try await store.load(file: text("file")), nil)
            case "list":
                let items = try await store.list().map { ["file": $0.0, "at": $0.1] as [String: Any] }
                return (items, nil)
            case "delete":
                try await store.delete(file: text("file"))
                return (true, nil)
            case "export":
                return (try await store.export(name: text("name"), base64: text("data")), nil)
            case "share":
                share(await store.exported(text("file")))
                return (true, nil)
            default:
                return (nil, "unknown")
            }
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func share(_ url: URL) {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        present(sheet, animated: true)
    }
}

// MARK: - 시작

@main
@objc(AppDelegate)
final class AppDelegate: UIResponder, UIApplicationDelegate {}

@objc(SceneDelegate)
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let main = MainController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = main
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillResignActive(_ scene: UIScene) { main.flush() }
}
