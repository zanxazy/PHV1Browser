import SwiftUI
import WebKit
import Photos

@main
struct MyBrowserApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject private var model = Model()
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Browser(web: model.web).ignoresSafeArea(edges: .bottom)
            Button { model.tap() } label: {
                ZStack {
                    Circle().fill(model.done ? Color.green : Color.orange)
                    if let p = model.progress {
                        Circle().trim(from: 0, to: max(p, 0.03))
                            .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90)).padding(6)
                        Text("\(Int(p * 100))%").font(.caption.bold())
                    } else {
                        Image(systemName: model.done ? "checkmark" : "arrow.down").font(.title2.bold())
                    }
                }
                .foregroundColor(.white).frame(width: 64, height: 64)
                .scaleEffect(model.done ? 1.25 : 1)
                .animation(.spring(), value: model.done)
                .animation(.linear, value: model.progress)
            }
            .padding(.trailing, 16).padding(.bottom, 80)
        }
        .alert(model.message ?? "", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct Browser: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

final class Model: NSObject, ObservableObject, WKNavigationDelegate, URLSessionDownloadDelegate {
    @Published var progress: Double?
    @Published var done = false
    @Published var message: String?
    let web: WKWebView
    private var task: URLSessionDownloadTask?

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let css = ".adsbytrafficjunky,[data-spot-id],.adContainer,.topAdContainer,.abovePlayer,.realsex,iframe[src*='trafficjunky']{display:none!important}"
        let js = "const s=document.createElement('style');s.textContent=\"\(css)\";document.documentElement.appendChild(s);"
        config.userContentController.addUserScript(
            WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true

        let hosts = ["trafficjunky", "trafficfactory", "doubleclick", "exoclick", "exosrv",
                     "juicyads", "popads", "adtng", "tsyndicate", "magsrv"]
        let rules: [[String: Any]] = hosts.map {
            ["trigger": ["url-filter": "\($0)\\.(com|net)"], "action": ["type": "block"]]
        }
        let json = String(data: try! JSONSerialization.data(withJSONObject: rules), encoding: .utf8)!
        let start = URLRequest(url: URL(string: "https://www.pornhub.com")!)
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "ads", encodedContentRuleList: json) { [web] list, _ in
            if let list { web.configuration.userContentController.add(list) }
            web.load(start)
        }
    }

    // Не даём рекламе уводить на чужие сайты
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let main = action.targetFrame?.isMainFrame ?? true
        let host = action.request.url?.host ?? ""
        let ours = host == "pornhub.com" || host.hasSuffix(".pornhub.com")
        decisionHandler(main && !ours ? .cancel : .allow)
    }

    @MainActor func tap() {
        if progress != nil { task?.cancel(); progress = nil; return }
        progress = 0
        done = false
        let js = """
        const key = Object.keys(window).find(k => k.startsWith('flashvars_'));
        if (!key) return null;
        const def = window[key].mediaDefinitions.find(d => d.format === 'mp4' && d.videoUrl);
        if (!def) return null;
        const list = await (await fetch(def.videoUrl, {credentials: 'include'})).json();
        list.sort((a, b) => (parseInt(b.quality) || 0) - (parseInt(a.quality) || 0));
        return list.length ? list[0].videoUrl : null;
        """
        web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self, self.progress != nil else { return }
            guard case .success(let value) = result, let s = value as? String,
                  let url = URL(string: s) else {
                self.fail("Откройте страницу видео. Если уже открыта, MP4 для него не найден.")
                return
            }
            self.download(url)
        }
    }

    @MainActor private func download(_ url: URL) {
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            guard self.progress != nil else { return }
            var request = URLRequest(url: url)
            request.setValue("https://www.pornhub.com/", forHTTPHeaderField: "Referer")
            let mine = cookies.filter { url.host?.hasSuffix($0.domain.trimmingCharacters(in: ["."])) == true }
            HTTPCookie.requestHeaderFields(with: mine).forEach {
                request.setValue($0.value, forHTTPHeaderField: $0.key)
            }
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
            self.task = session.downloadTask(with: request)
            self.task?.resume()
            session.finishTasksAndInvalidate()
        }
    }

    private func fail(_ text: String) { progress = nil; message = text }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloadTask == task, progress != nil, totalBytesExpectedToWrite > 0 else { return }
        progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        guard (200..<300).contains(code),
              (try? FileManager.default.moveItem(at: location, to: file)) != nil else {
            fail("Ошибка загрузки (\(code))")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
            }) { ok, _ in
                try? FileManager.default.removeItem(at: file)
                DispatchQueue.main.async {
                    self.progress = nil
                    if !ok { self.message = "Не удалось сохранить. Проверьте доступ к Фото."; return }
                    self.done = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.done = false }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, task == self.task, (error as NSError).code != NSURLErrorCancelled {
            fail(error.localizedDescription)
        }
    }
}
