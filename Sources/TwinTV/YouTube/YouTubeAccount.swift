import CryptoKit
import Foundation
import Observation
import SwiftUI
import WebKit

/// YouTube 账号：用户在应用内的网页窗口里自己登录 Google，应用取出 youtube.com 的会话 Cookie，
/// 只存钥匙串；之后的接口请求带上这些 Cookie 与网页版相同的 `SAPISIDHASH` 授权头。
/// 密码只在 Google 的页面里输入，应用不读取。
@MainActor
@Observable
final class YouTubeAccount {
    static let shared = YouTubeAccount()
    private static let keychainAccount = "youtube-cookies"

    private(set) var isLoggedIn = false
    private(set) var sessionVersion = 0
    /// 带着 Cookie 请求，YouTube 却按未登录回应（logged_in=0）：浏览器里的会话已轮换或退出，需要重新导入。
    private(set) var sessionExpired = false
    private var cookies: [String: String] = [:]

    private init() {
        if let saved = Keychain.loadCookies(account: Self.keychainAccount), saved["SAPISID"] != nil {
            cookies = saved
            isLoggedIn = true
        }
    }

    /// 网页登录完成后调用：保存 Cookie。
    func didLogin(_ newCookies: [String: String]) {
        cookies = newCookies
        Keychain.saveCookies(newCookies, account: Self.keychainAccount)
        isLoggedIn = newCookies["SAPISID"] != nil
        sessionExpired = false
        sessionVersion += 1
    }

    func markExpired() {
        guard isLoggedIn, !sessionExpired else { return }
        sessionExpired = true
    }

    /// YouTube 在响应里轮换的 Cookie（例如 __Secure-1PSIDTS）：只更新已有的那几个，保持会话不过期。
    func rotate(_ updated: [String: String]) {
        guard isLoggedIn else { return }
        var changed = false
        for (name, value) in updated where cookies[name] != nil && cookies[name] != value && !value.isEmpty {
            cookies[name] = value
            changed = true
        }
        if changed { Keychain.saveCookies(cookies, account: Self.keychainAccount) }
    }

    func logout() async {
        Keychain.deleteCookies(account: Self.keychainAccount)
        cookies = [:]
        isLoggedIn = false
        sessionExpired = false
        sessionVersion += 1
        // 同时清掉网页里的登录状态，否则嵌入式播放器与登录窗口仍是登录的。
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let google = records.filter { $0.displayName.contains("youtube") || $0.displayName.contains("google") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: google)
    }

    /// Cookie 头与 `SAPISIDHASH <时间戳>_<sha1(时间戳 SAPISID origin)>`；未登录返回 nil。
    func authorization() -> (cookie: String, header: String)? {
        guard isLoggedIn, let sapisid = cookies["SAPISID"] ?? cookies["__Secure-3PAPISID"] else { return nil }
        let ts = Int(Date().timeIntervalSince1970)
        func hash(_ secret: String) -> String {
            Insecure.SHA1.hash(data: Data("\(ts) \(secret) https://www.youtube.com".utf8)).map { String(format: "%02x", $0) }.joined()
        }
        // 与网页版一致：SAPISIDHASH，再附上 1P / 3P 版本（较新的会话会校验）。
        var parts = ["SAPISIDHASH \(ts)_\(hash(sapisid))"]
        if let p1 = cookies["__Secure-1PAPISID"] { parts.append("SAPISID1PHASH \(ts)_\(hash(p1))") }
        if let p3 = cookies["__Secure-3PAPISID"] { parts.append("SAPISID3PHASH \(ts)_\(hash(p3))") }
        let cookie = cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        return (cookie, parts.joined(separator: " "))
    }
}

/// Google 登录窗口（WKWebView）。登录成功（出现 SAPISID Cookie）后自动关闭。
struct YouTubeLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var status = "请在下方登录 Google 账号"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(status).font(TwinFont.body).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
            }
            .padding(12)
            LoginWebView { cookies in
                YouTubeAccount.shared.didLogin(cookies)
                status = "登录成功"
                dismiss()
            }
        }
        .frame(width: 520, height: 680)
    }
}

private struct LoginWebView: NSViewRepresentable {
    let onLogin: @MainActor ([String: String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLogin: onLogin) }

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        let url = URL(
            string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F")!
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onLogin: @MainActor ([String: String]) -> Void
        private var done = false

        init(onLogin: @escaping @MainActor ([String: String]) -> Void) { self.onLogin = onLogin }

        /// 每次页面加载完检查 youtube.com 的 Cookie 里是否已有 SAPISID（登录完成的标志）。
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !done else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let yt = cookies.filter { $0.domain.hasSuffix("youtube.com") }
                guard yt.contains(where: { $0.name == "SAPISID" }) else { return }
                var dict: [String: String] = [:]
                for c in yt { dict[c.name] = c.value }
                Task { @MainActor in
                    guard !self.done else { return }
                    self.done = true
                    self.onLogin(dict)
                }
            }
        }
    }
}
