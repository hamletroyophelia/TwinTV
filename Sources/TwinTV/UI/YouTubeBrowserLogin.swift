import SwiftUI

/// YouTube 登录（不用任何 API）：在默认浏览器里登录 youtube.com，回来点“导入”，读取该浏览器的 youtube.com 登录 Cookie。
struct YouTubeBrowserLogin: View {
    var compact = false
    @State private var account = YouTubeAccount.shared
    @State private var openedBrowser = false
    @State private var importing = false
    @State private var error: String?
    /// 要导入的浏览器：默认是系统默认浏览器，可以换成其他已安装的。
    @State private var chosenID: String?

    private var installed: [BrowserCookieImporter.Browser] {
        BrowserCookieImporter.browsers.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }

    private var browser: BrowserCookieImporter.Browser {
        installed.first { $0.bundleID == chosenID } ?? BrowserCookieImporter.defaultBrowser
    }

    var body: some View {
        VStack(alignment: compact ? .center : .leading, spacing: TwinSpacing.sPlus) {
            HStack(spacing: TwinSpacing.s) {
                Button("在 \(browser.name) 中登录 YouTube") {
                    BrowserCookieImporter.openSignInPage(in: browser)
                    openedBrowser = true
                    error = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(TwinTheme.youtube)
                Button(importing ? "正在导入…" : "导入 \(browser.name) 的登录") { importLogin() }
                    .disabled(importing)
                if installed.count > 1 {
                    Menu {
                        ForEach(installed, id: \.bundleID) { b in
                            Button(b.name) { chosenID = b.bundleID; error = nil }
                        }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("换一个浏览器导入")
                }
            }
            if openedBrowser {
                Text("在 \(browser.name) 里登录完成后，回到这里点“导入”。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(TwinTheme.youtubeText)
                    .multilineTextAlignment(compact ? .center : .leading)
            }
            Text(note)
                .font(.caption).foregroundStyle(.tertiary)
                .multilineTextAlignment(compact ? .center : .leading)
        }
    }

    private var note: String {
        browser.chromium != nil
            ? "只读取 \(browser.name) 里 youtube.com 的登录信息，保存在本机钥匙串；macOS 会询问是否允许读取“\(browser.chromium!.service)”。"
            : "只读取 Safari 里 youtube.com 的登录信息，保存在本机钥匙串；需要在“系统设置 › 隐私与安全性 › 完全磁盘访问权限”中允许双台。"
    }

    private func importLogin() {
        importing = true
        error = nil
        let b = browser
        Task {
            let result = await Task.detached { () -> Result<[String: String], BrowserCookieImporter.ImportError> in
                do { return .success(try BrowserCookieImporter.importYouTubeCookies(from: b)) } catch let e as BrowserCookieImporter.ImportError {
                    return .failure(e)
                } catch {
                    return .failure(.init(error.localizedDescription))
                }
            }.value
            importing = false
            switch result {
            case .success(let cookies): account.didLogin(cookies)
            case .failure(let e): error = e.message
            }
        }
    }
}
