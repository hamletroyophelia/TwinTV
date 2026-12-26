import SwiftUI

enum TwinPrivacy {
    static let version = 1
    static let versionKey = "privacy.youtube.version"
    static let terms = URL(string: "https://www.youtube.com/t/terms")!
    static let googlePrivacy = URL(string: "https://policies.google.com/privacy?hl=zh-CN")!
    static let project = URL(string: "https://github.com/hamletroyophelia/TwinTV")!

    static func needsConsent(youtube: Bool, accepted: Int) -> Bool {
        youtube && accepted != version
    }

    /// The copy shown before first use and in Settings is the same file as on GitHub.
    static let document: String? = {
        let urls = [Bundle.main.url(forResource: "PRIVACY", withExtension: "md"),
                    ResourcePaths.development?.deletingLastPathComponent().appendingPathComponent("PRIVACY.md")]
        for case let url? in urls {
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text }
        }
        return nil
    }()
}

struct PrivacyDocumentView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("隐私说明与使用条款").font(TwinFont.videoTitle)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: TwinSpacing.m) {
                    if let text = TwinPrivacy.document {
                        ForEach(Array(text.components(separatedBy: "\n\n").dropFirst().enumerated()), id: \.offset) { _, block in
                            if block.hasPrefix("## ") {
                                Text(String(block.dropFirst(3))).font(TwinFont.sectionTitle).padding(.top, 6)
                            } else {
                                Text((try? AttributedString(markdown: block)) ?? AttributedString(block))
                                    .font(TwinFont.body).lineSpacing(4)
                            }
                        }
                    } else {
                        Text("应用包中缺少隐私说明，请重新安装。")
                    }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
        }.frame(width: 620, height: 456)
    }
}

/// Resolve the first choice without creating feed presenters, web views or credential tasks.
struct PlatformConsentView: View {
    let firstLaunch: Bool
    let accept: () -> Void
    let decline: () -> Void
    @State private var reading = false
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 15) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().frame(width: 68, height: 68).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    Text(firstLaunch ? "欢迎使用双台 TwinTV" : "在 TwinTV 中启用 YouTube").font(TwinFont.pageTitle)
                    Text("你可以随时在“设置 → 通用”调整使用的平台。")
                        .font(TwinFont.body).foregroundStyle(.secondary)
                }
            }
            Divider()
            row("play.rectangle", "观看 YouTube", "通过 YouTube API 服务浏览内容。官方播放器会连接 Google，可能展示广告并使用 Cookie。")
            row("person.crop.circle", "选择是否登录", "浏览公开频道和打开视频链接无需登录。连接 Google 可只读访问订阅与喜欢的视频。")
            row("internaldrive", "数据留在这台 Mac", "搜索、续播和本机媒体库按身份保存，可随时清除。登录凭据由 macOS 钥匙串保管。")
            VStack(alignment: .leading, spacing: 7) {
                Text("启用 YouTube 即表示同意隐私说明并接受 YouTube 服务条款。")
                    .font(TwinFont.small).foregroundStyle(.secondary)
                HStack(spacing: 18) {
                    Button("隐私说明与使用条款") { reading = true }.buttonStyle(.link)
                    Link("YouTube 服务条款", destination: TwinPrivacy.terms)
                    Link("Google 隐私权政策", destination: TwinPrivacy.googlePrivacy)
                }.font(TwinFont.small)
            }
            HStack {
                Button(firstLaunch ? "仅使用哔哩哔哩" : "取消", action: decline)
                Spacer()
                Button(firstLaunch && bilibiliOn ? "同意并使用双平台" : "同意并启用 YouTube", action: accept)
                    .buttonStyle(.borderedProminent).disabled(TwinPrivacy.document == nil)
            }.controlSize(.large)
            if TwinPrivacy.document == nil {
                Text("隐私说明未能载入，请重新安装后启用 YouTube。").foregroundStyle(.red)
            }
        }
        .frame(maxWidth: 548, alignment: .leading)
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .sheet(isPresented: $reading) { PrivacyDocumentView() }
    }

    private func row(_ symbol: String, _ name: String, _ description: String) -> some View {
        HStack(alignment: .top, spacing: TwinSpacing.mPlus) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor).frame(width: 28, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Text(name).font(TwinFont.sectionTitle)
                Text(description).font(TwinFont.body).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
            }
        }
    }
}

struct TwinTVLaunchView: View {
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(TwinPrivacy.versionKey) private var accepted = 0
    @State private var incomingURL: URL?
    @State private var startedBilibili = false
    @State private var restoredYouTube = false

    private var waitingForAccounts: Set<RecPlatform> {
        var waiting: Set<RecPlatform> = []
        if bilibiliOn && (!startedBilibili || AccountModel.shared.isRestoring) { waiting.insert(.bilibili) }
        if youtubeOn && (!restoredYouTube || YouTubeAccount.shared.restoring) { waiting.insert(.youtube) }
        return waiting
    }

    var body: some View {
        Group {
            if TwinPrivacy.needsConsent(youtube: youtubeOn, accepted: accepted) {
                GeometryReader { proxy in
                    ScrollView {
                        PlatformConsentView(firstLaunch: true) {
                            accepted = TwinPrivacy.version
                        } decline: {
                            bilibiliOn = true
                            youtubeOn = false
                            if let pending = incomingURL, let match = LinkRouter.parse(pending),
                               case .youtube = match.cardItem.target { incomingURL = nil }
                        }
                        .padding(.vertical, 28)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
                .background(LinearGradient(colors: [TwinTheme.bilibili.opacity(0.09), TwinTheme.background, Color.accentColor.opacity(0.09)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(minWidth: 900, minHeight: 552)
            } else {
                MainView(incomingURL: $incomingURL, waitingForAccounts: waitingForAccounts)
                    .onChange(of: bilibiliOn, initial: true) { _, on in
                        if on { AccountModel.shared.restore() }
                        startedBilibili = on
                    }
                    .task(id: youtubeOn) {
                        restoredYouTube = false
                        guard youtubeOn else { YouTubeAccount.shared.cancel(); return }
                        await YouTubeAccount.shared.restore()
                        if !Task.isCancelled { restoredYouTube = true }
                    }
            }
        }
        .onOpenURL { url in if LinkRouter.parse(url) != nil { incomingURL = url } }
    }
}
