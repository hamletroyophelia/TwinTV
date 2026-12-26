import SwiftUI
import UniformTypeIdentifiers

struct YouTubeConnectionView: View {
    @State private var account = YouTubeAccount.shared
    @State private var choosingFile = false
    @State private var showKey = false
    @State private var key = ""
    @State private var confirmRemoveKey = false
    @State private var confirmLogout = false
    @State private var confirmLocalClear = false
    @State private var readingPolicy = false
    @State private var confirmLegacyRemoval = false
    @State private var confirmImport = false
    @State private var confirmDeleteOriginals = false
    @State private var library = YouTubeLibrary.shared

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            if account.isLoggedIn {
                LabeledContent("Google 账号", value: "已连接 · 只读")
                Button("断开连接…") { confirmLogout = true }.disabled(account.working || account.restoring)
            } else if account.needsRemoval {
                Button("重试移除授权信息") { Task { await account.logout() } }
            } else {
                Text("使用公开频道和本机媒体库无需登录。读取自己的 YouTube 订阅或喜欢的视频，需要 Google 授权。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if account.waitingForBrowser {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("等待浏览器授权…")
                        Button("取消") { account.cancel() }
                    }
                } else {
                    HStack {
                        Button("选择桌面客户端 JSON 并连接…") { choosingFile = true }
                            .disabled(account.working || account.restoring)
                        Link("配置说明", destination: URL(string: "https://github.com/hamletroyophelia/TwinTV#youtube")!)
                    }
                }
            }
            if let notice = account.notice {
                Text(notice).font(TwinFont.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !account.isLoggedIn, !account.needsRemoval {
                    Button("重新读取钥匙串") { Task { await account.restore() } }.disabled(account.working)
                }
            }
            DisclosureGroup(account.hasAPIKey ? "公开数据密钥 · 已配置" : "配置公开数据密钥（可选）", isExpanded: $showKey) {
                VStack(alignment: .leading, spacing: TwinSpacing.s) {
                    Text("使用自己的 YouTube Data API v3 密钥可搜索全站视频、查看频道播单和评论。密钥保存在本机钥匙串，会消耗对应项目配额。")
                        .font(TwinFont.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        SecureField("API 密钥", text: $key)
                        Button("保存") {
                            let value = key
                            key = ""
                            Task { await account.configureAPIKey(value) }
                        }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if account.hasAPIKey {
                            Button("移除…") { confirmRemoveKey = true }
                        }
                    }
                    .disabled(account.working || account.restoring)
                }.padding(.top, TwinSpacing.s)
            }
            HStack {
                Button("清空当前身份的本机数据…") { confirmLocalClear = true }
                    .disabled(account.working || account.restoring)
                Spacer()
                Button("隐私说明与使用条款") { readingPolicy = true }.buttonStyle(.link)
            }
            if library.hasLegacyOriginals {
                HStack {
                    if library.canImportLegacy {
                        Button("导入旧版观看和续播记录…") { confirmImport = true }
                    }
                    Button("删除旧版记录原件…") { confirmDeleteOriginals = true }
                }
                .disabled(account.working || account.restoring)
            }
            HStack {
                Link("管理 Google 授权", destination: URL(string: "https://myaccount.google.com/connections")!)
                Spacer()
                Button("清理旧版登录信息…") { confirmLegacyRemoval = true }
                    .help("仅移除旧版 TwinTV 存放在钥匙串里的 YouTube 登录记录")
            }.font(TwinFont.small)
        }
        .onChange(of: account.scope) {
            key = ""
            confirmLocalClear = false
            confirmImport = false
            confirmDeleteOriginals = false
            confirmLogout = false
        }
        .sheet(isPresented: $readingPolicy) { PrivacyDocumentView() }
        .confirmationDialog("清空当前\(account.isLoggedIn ? "账号" : "访客")的 YouTube 本机数据？", isPresented: $confirmLocalClear) {
            Button("清空本机数据", role: .destructive) {
                NotificationCenter.default.post(name: .twinClearYouTubeLocalData, object: nil)
                YouTubeLibrary.shared.clearLocalData()
                account.showNotice("已清空当前身份的 YouTube 本机数据。")
            }
        } message: {
            Text("将关闭 YouTube 播放，移除本机观看、续播、搜索、兴趣记录、关注、收藏和稍后看。保留共用清单、书签及授权，不会修改 YouTube 账号。")
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): account.connect(file: url)
            case .failure: account.showNotice("无法读取所选文件，请重试。")
            }
        }
        .confirmationDialog("断开 Google 授权？", isPresented: $confirmLogout) {
            Button("断开连接", role: .destructive) { Task { await account.logout() } }
        } message: { Text("移除本机授权、授权内容缓存与兴趣记录，并请求 Google 撤销访问权限。保留自行添加的本机列表和续播位置。") }
        .confirmationDialog("移除本机的公开数据密钥？", isPresented: $confirmRemoveKey) {
            Button("移除密钥", role: .destructive) { Task { await account.configureAPIKey("") } }
        }
        .confirmationDialog("移除旧版 TwinTV 的 YouTube 登录信息？", isPresented: $confirmLegacyRemoval) {
            Button("移除旧版记录", role: .destructive) {
                Task {
                    do {
                        try await CredentialStore.shared.remove(account: "youtube-cookies")
                        account.showNotice("已清理旧版钥匙串记录。")
                    } catch { account.showNotice(YouTubeAccount.describe(error)) }
                }
            }
        } message: { Text("浏览器和当前 Google 授权不受影响。") }
        .confirmationDialog("将旧版观看和续播记录导入\(account.isLoggedIn ? "当前 Google 账号" : "当前访客")？", isPresented: $confirmImport) {
            Button("导入到当前身份") {
                let result = library.importLegacy()
                account.showNotice("已导入 \(result.watched) 条观看记录和 \(result.positions) 个续播位置。")
            }
        } message: { Text("旧记录未区分账号。此操作只分配一次，已有进度优先。") }
        .confirmationDialog("永久删除旧版观看和续播记录原件？", isPresented: $confirmDeleteOriginals) {
            Button("删除旧版记录原件", role: .destructive) { library.removeLegacyOriginals() }
        } message: {
            Text("旧版记录没有区分账号。删除后不能再导入，已导入的副本和当前记录会保留。")
        }
        .onDisappear { key = "" }
    }
}

extension Notification.Name {
    static let twinClearYouTubeLocalData = Notification.Name("TwinTVClearYouTubeLocalData")
}
