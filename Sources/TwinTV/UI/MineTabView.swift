import CoreImage.CIFilterBuiltins
import SwiftUI

/// “我的”，照 wiliwili `mine_tab.xml`：顶部是用户信息（头像、昵称、等级、硬币、关注、粉丝），
/// 下面是“历史记录 我的收藏 我的订阅 我的追番 我的追剧 稍后再看”。未登录时显示“点击登录”。
struct MineTabView: View {
    enum Tab: CaseIterable, Hashable {
        case history, collection, subscription, anime, series, later

        var title: String {
            switch self {
            case .history: tr("wiliwili/mine/history")
            case .collection: tr("wiliwili/mine/collection")
            case .subscription: tr("wiliwili/mine/subscription")
            case .anime: tr("wiliwili/mine/anime")
            case .series: tr("wiliwili/mine/series")
            case .later: tr("wiliwili/mine/later")
            }
        }
    }

    let onSelect: (VideoCardItem) -> Void
    @State private var account = AccountModel.shared
    @Binding var tab: Tab
    @State private var showLogin = false
    @State private var showInbox = false
    @State private var confirmExit = false
    @State private var feeds = MineFeedsState()

    var body: some View {
        VStack(spacing: 0) {
            if account.isLoggedIn {
                header
                    .padding(.horizontal, TwinSpacing.xl)
                    .padding(.top, TwinSpacing.titleBar)
                    .padding(.bottom, TwinSpacing.s)
                accountNotice
                HStack {
                    TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title)
                    Spacer()
                }
                .padding(.horizontal, TwinSpacing.l)
                content
            } else {
                guest
            }
        }
        .sheet(isPresented: $showLogin) { QRLoginView() }
        .sheet(isPresented: $showInbox) {
            InboxView(onOpen: { item in
                showInbox = false
                onSelect(item)
            }, onClose: { showInbox = false })
        }
        .confirmationDialog("退出当前哔哩哔哩账号？", isPresented: $confirmExit) {
            Button("退出登录", role: .destructive) { Task { await account.logout() } }
        } message: { Text("将关闭当前哔哩哔哩播放，保留下载、书签和本机记录。") }
        .onChange(of: account.sessionVersion) {
            showInbox = false
            confirmExit = false
            feeds = MineFeedsState()
        }
    }

    @ViewBuilder
    private var accountNotice: some View {
        if let message = account.message {
            HStack(spacing: TwinSpacing.s) {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(TwinFont.small).foregroundStyle(.secondary)
                Button(account.needsRemoval ? "重试移除" : "重试") { account.retry() }
            }
            .padding(.horizontal, TwinSpacing.l)
            .padding(.vertical, TwinSpacing.s)
        }
    }

    private var guest: some View {
        VStack(spacing: TwinSpacing.l) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(TwinTheme.bilibili)
                .frame(width: 88, height: 88)
                .twinTintedGlass(in: Circle(), accent: TwinTheme.bilibili)
                .accessibilityHidden(true)
            VStack(spacing: TwinSpacing.s) {
                Text("我的哔哩哔哩").font(TwinFont.pageTitle)
                Text("登录后查看历史记录、收藏夹、追番和稍后再看。")
                    .font(TwinFont.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if account.isRestoring {
                ProgressView("正在恢复登录…")
            } else {
                Button { showLogin = true } label: {
                    Label("扫码登录", systemImage: "qrcode.viewfinder")
                        .font(TwinFont.tab).padding(.horizontal, TwinSpacing.xl).padding(.vertical, TwinSpacing.sPlus)
                        .twinCapsule(.filled(TwinTheme.bilibili)).foregroundStyle(.white)
                }
                .buttonStyle(.twinPress)
                accountNotice
            }
            Text("使用哔哩哔哩手机客户端扫码，登录信息保存在本机钥匙串。")
                .font(TwinFont.small).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(TwinSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: TwinSpacing.l) {
            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.tertiary)
                .overlay { RemoteImage(url: account.user.flatMap { BiliImage.url($0.face, BiliImage.faceExt) }, width: 64) }
                .frame(width: 64, height: 64)
            .clipShape(Circle())

            if let user = account.user {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(user.name).font(.system(size: 18, weight: .semibold))
                        Text("LV\(user.level)")
                            .font(.system(size: TwinFont.Size.tiny, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, TwinSpacing.xs)
                            .background(TwinTheme.bilibili, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
                    }
                    HStack(spacing: 18) {
                        stat(String(format: "%.0f", user.coins), tr("wiliwili/mine/coin"))
                        stat(TwinFormat.num2w(user.following), tr("wiliwili/mine/following"))
                        stat(TwinFormat.num2w(user.follower), tr("wiliwili/mine/follower"))
                    }
                }
                Spacer()
            } else {
                if account.message == nil { ProgressView().controlSize(.small) }
                Text(account.message == nil ? "正在读取个人资料…" : "已登录哔哩哔哩").font(TwinFont.sectionTitle)
                Spacer()
            }
            Button { showInbox = true } label: { Label("互动消息", systemImage: "bell") }
            Button("退出登录…") { confirmExit = true }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(spacing: TwinSpacing.xs) {
            Text(value).font(TwinFont.subTab)
            Text(label).font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .history: VideoGridView(presenter: feeds.history, onSelect: onSelect)
        case .later: VideoGridView(presenter: feeds.later, onSelect: onSelect)
        case .anime: VideoGridView(presenter: feeds.anime, onSelect: onSelect)
        case .series: VideoGridView(presenter: feeds.series, onSelect: onSelect)
        case .collection: FavoriteFoldersView(type: 1, onSelect: onSelect).id(account.sessionVersion)
        case .subscription: FavoriteFoldersView(type: 2, onSelect: onSelect).id(account.sessionVersion)
        }
    }
}

/// “我的”各列表的数据，账号变化时整体换新。
@MainActor
struct MineFeedsState {
    let history = FeedPresenter.history()
    let later = FeedPresenter.watchLater()
    let anime = FeedPresenter.myBangumi(type: 1)
    let series = FeedPresenter.myBangumi(type: 2)
}

/// 收藏夹列表 → 点开后显示夹内视频，对应 wiliwili `MineCollection` 与 `MineCollectionVideoList`。
struct FavoriteFoldersView: View {
    let type: Int
    let onSelect: (VideoCardItem) -> Void
    @State private var folders: [FavoriteFolder] = []
    @State private var isLoading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var opened: FavoriteFolder?
    @State private var openedFeed: FeedPresenter?

    var body: some View {
        if let opened, let openedFeed {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    self.opened = nil
                    self.openedFeed = nil
                } label: {
                    Label(opened.title, systemImage: "chevron.left").font(.system(size: TwinFont.Size.lead, weight: .medium))
                }
                .buttonStyle(.twinPress)
                .padding(.horizontal, TwinSpacing.xl)
                .padding(.top, TwinSpacing.s)
                VideoGridView(presenter: openedFeed, onSelect: onSelect)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 20)], spacing: 20) {
                    ForEach(folders) { folder in
                        Button {
                            opened = folder
                            openedFeed = .favoriteVideos(folder: folder)
                        } label: {
                            folderCard(folder)
                        }
                        .buttonStyle(.twinPress)
                    }
                }
                .padding(TwinSpacing.xl)
            }
            .overlay {
                if folders.isEmpty {
                    if isLoading {
                        ProgressView()
                    } else if let error {
                        TwinEmptyState(
                            systemImage: "exclamationmark.triangle",
                            message: error,
                            actionTitle: tr("wiliwili/home/common/refresh")
                        ) { Task { await load(force: true) } }
                    } else if loaded {
                        TwinEmptyState(message: type == 1 ? "暂无收藏夹" : "暂无订阅合集")
                    }
                }
            }
            .task { await load() }
        }
    }

    private func folderCard(_ f: FavoriteFolder) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TwinTheme.placeholder
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay { Image(systemName: "star").font(.largeTitle).foregroundStyle(.tertiary) }
                .overlay { RemoteImage(url: BiliImage.url(f.cover, BiliImage.horizontalExt), width: 240) }
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.small))
            Text(f.title).font(.system(size: TwinFont.Size.lead, weight: .medium)).lineLimit(1)
            Text("\(f.mediaCount)\(tr("wiliwili/mine/num"))").font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey)
        }
    }

    private func load(force: Bool = false) async {
        guard force || folders.isEmpty else { return }
        let cookieMid = UInt64(await BiliHTTP.shared.cookies.userID)
        let resolvedMid = AccountModel.shared.user?.mid ?? cookieMid
        guard let mid = resolvedMid, mid > 0 else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            folders = try await BiliAPI.getFavoriteFolders(mid: mid, index: 1, num: 50, type: type).list
            loaded = true
        } catch {
            guard !error.isCancellation else { return }
            self.error = (error as? BiliError)?.message ?? error.localizedDescription
        }
    }
}

/// 扫码登录对话框，照 wiliwili `mine_qr_login.xml`：标题、二维码、状态提示。
struct QRLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = QRLoginModel()

    var body: some View {
        VStack(spacing: TwinSpacing.mPlus) {
            Text(tr("wiliwili/mine/login/scan")).font(.system(size: 17, weight: .semibold))
            ZStack {
                RoundedRectangle(cornerRadius: TwinRadius.control).fill(.white).frame(width: 220, height: 220)
                switch model.state {
                case .loading:
                    ProgressView()
                case .waiting(let url), .confirming(let url):
                    if let image = Self.qrImage(url) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 200, height: 200)
                    }
                case .expired:
                    Button(tr("wiliwili/home/common/refresh")) { model.start() }
                case .success:
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 60)).foregroundStyle(TwinTheme.success)
                case .failed(let message):
                    VStack {
                        Text(message).foregroundStyle(.black)
                        Button(tr("wiliwili/home/common/refresh")) { model.start() }
                    }
                }
            }
            Text(statusText).font(TwinFont.body).foregroundStyle(TwinTheme.fontGrey)
            Button("取消") { dismiss() }
        }
        .padding(28)
        .frame(width: 320)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.state) {
            if model.state == .success {
                Task {
                    try? await Task.sleep(for: .seconds(0.8))
                    dismiss()
                }
            }
        }
    }

    private var statusText: String {
        switch model.state {
        case .loading: tr("wiliwili/mine/login/loading")
        case .waiting: tr("wiliwili/mine/login/hint")
        case .confirming: tr("wiliwili/mine/login/need_confirm")
        case .expired: tr("wiliwili/mine/login/qr_not_available")
        case .success: tr("wiliwili/mine/login/success")
        case .failed: "未能完成登录"
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
