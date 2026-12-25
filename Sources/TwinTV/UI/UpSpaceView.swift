import AppKit
import SwiftUI

/// 打开 UP 主空间的动作，由 MainView 注入；播放页、评论区、动态等任何位置点头像或名字都可以调用。
struct OpenUpSpaceAction: Sendable {
    var action: @MainActor (UInt64) -> Void = { _ in }
    @MainActor func callAsFunction(_ mid: UInt64) { if mid != 0 { action(mid) } }
}

/// 从页面内部打开一张卡片（视频、直播间等），由主界面负责导航。
/// `handoff` 为 `.continued` 时是播完连播，主界面保持当前小窗，也不收起下面的页面。
struct OpenCardAction: Sendable {
    var action: @MainActor (VideoCardItem, ShellLogic.Handoff) -> Void = { _, _ in }
    @MainActor func callAsFunction(_ item: VideoCardItem, handoff: ShellLogic.Handoff = .chosen) {
        action(item, handoff)
    }
}

extension EnvironmentValues {
    @Entry var openUpSpace = OpenUpSpaceAction()
    @Entry var openCard = OpenCardAction()
}

/// UP 主空间，照 wiliwili `mine_space` / `PlayerActivity` 里的 UP 主页：横幅、头像、名字、等级、认证、签名、
/// 粉丝 / 关注 / 获赞 / 投稿数、关注按钮，下方是投稿网格（最新发布 / 最多播放，支持在投稿里搜索）、播单（合集与视频列表）与图文帖子。
struct UpSpaceView: View {
    enum SpaceTab: String, CaseIterable, Hashable {
        case videos, playlists, posts
        var title: String {
            switch self {
            case .videos: "投稿"
            case .playlists: "播单"
            case .posts: "图文帖子"
            }
        }
    }

    let mid: UInt64
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void

    @State private var profile: SpaceProfile?
    @State private var spaceTab: SpaceTab = .videos
    @State private var order: BiliAPI.SpaceOrder = .pubdate
    @State private var query = ""
    @State private var submitted = ""
    @State private var feed: FeedPresenter?
    @State private var postFeed: CommunityPostPresenter?
    @State private var playlists: [SpacePlaylist] = []
    @State private var playlistsLoaded = false
    @State private var playlistsLoading = false
    @State private var playlistsPage = 0
    @State private var playlistsHasNext = true
    @State private var playlistsError: String?
    @State private var selectedPlaylist: SpacePlaylist?
    @State private var playlistFeed: FeedPresenter?
    @State private var playAllHovered = false
    @State private var following = false
    @State private var toasts = TwinToastState()
    @State private var account = AccountModel.shared

    private let playlistColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 330), spacing: TwinSpacing.grid, alignment: .top)
    ]

    private var profileURL: URL? {
        URL(string: "https://space.bilibili.com/\(mid)")
    }

    private var stats: [CreatorProfileStat] {
        [
            CreatorProfileStat(value: profile.map { TwinFormat.num2w($0.fans) } ?? "-", label: "粉丝"),
            CreatorProfileStat(value: profile.map { TwinFormat.num2w($0.attention) } ?? "-", label: "关注"),
            CreatorProfileStat(value: profile.map { TwinFormat.num2w($0.likeCount) } ?? "-", label: "获赞"),
            CreatorProfileStat(value: profile.map { TwinFormat.num2w($0.archiveCount) } ?? "-", label: "投稿"),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            CreatorProfileHeader(
                accent: TwinTheme.bilibili,
                platformLabel: "Bilibili",
                bannerURL: BiliImage.url(profile?.banner ?? "", ""),
                avatarURL: BiliImage.url(profile?.face ?? "", ""),
                name: profile?.name ?? " ",
                isNameEmphasized: profile?.isVip == true,
                handle: "UID \(mid)",
                level: profile?.level,
                official: profile?.official ?? "",
                bio: profile?.sign ?? "",
                stats: stats,
                isFollowing: following,
                followTitle: following ? "已关注" : "关注",
                followHelp: account.isLoggedIn ? "" : "登录后可以关注",
                profileURL: profileURL,
                onClose: onClose,
                onToggleFollow: toggleFollow,
                onCopyLink: copyProfileLink
            )

            filterBar

            Rectangle()
                .fill(TwinTheme.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, TwinSpacing.page)
                .padding(.bottom, TwinSpacing.xs)

            contentArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TwinTheme.background)
        .twinToast(toasts)
        .task(id: mid) {
            postFeed = .bilibili(hostMid: mid)
            resetPlaylists()
            if let p = try? await BiliAPI.getSpaceProfile(mid: mid) {
                profile = p
                following = p.following
            }
        }
        .task(id: "\(mid)|\(order.rawValue)|\(submitted)") {
            feed = .space(mid: mid, order: order, keyword: submitted)
        }
        .task(id: "\(mid)|\(spaceTab.rawValue)") {
            if spaceTab == .playlists, !playlistsLoaded {
                await loadPlaylists(reset: true)
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        switch spaceTab {
        case .videos:
            if let feed {
                VideoGridView(presenter: feed, onSelect: onSelect)
                    .id(ObjectIdentifier(feed))
            } else {
                Spacer()
            }
        case .playlists:
            playlistsSection
        case .posts:
            if let postFeed {
                CommunityPostFeedView(
                    presenter: postFeed,
                    onSelectVideo: onSelect,
                    topPadding: TwinSpacing.s,
                    emptyMessage: "TA 还没有发布图文帖子"
                )
                .id(ObjectIdentifier(postFeed))
            } else {
                Spacer()
            }
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: TwinSpacing.m) {
            TwinTabBar(
                tabs: SpaceTab.allCases,
                selection: $spaceTab,
                title: \.title,
                compact: true,
                accent: TwinTheme.bilibili
            )

            if spaceTab == .videos {
                if submitted.isEmpty {
                    TwinFilterMenu(
                        systemImage: "arrow.up.arrow.down",
                        options: BiliAPI.SpaceOrder.allCases,
                        selection: $order,
                        title: \.title
                    )
                } else {
                    HStack(spacing: TwinSpacing.s) {
                        Text("搜索：“\(submitted)”")
                            .font(TwinFont.small)
                            .foregroundStyle(TwinTheme.textStrong)
                        Button {
                            withAnimation(TwinMotion.quick) {
                                submitted = ""
                                query = ""
                            }
                        } label: {
                            Label("清除", systemImage: "xmark.circle.fill")
                                .font(TwinFont.caption)
                                .foregroundStyle(TwinTheme.bilibiliText)
                        }
                        .buttonStyle(.twinPress)
                    }
                    .padding(.horizontal, TwinSpacing.m)
                    .frame(height: 28)
                    .twinCapsule(.tinted(TwinTheme.bilibili))
                }
            }

            Spacer()

            if spaceTab == .videos {
                HStack(spacing: TwinSpacing.s) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("搜索 TA 的视频", text: $query)
                        .textFieldStyle(.plain)
                        .font(TwinFont.body)
                        .onSubmit { submitted = query.trimmingCharacters(in: .whitespaces) }
                    if !query.isEmpty || !submitted.isEmpty {
                        Button {
                            query = ""
                            submitted = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: TwinFont.Size.small))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.twinIcon)
                        .twinIconLabel("清除搜索")
                    }
                }
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(width: 228, height: 32)
                .twinGlass(in: Capsule(), interactive: true)
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.bottom, TwinSpacing.sPlus)
    }

    // MARK: - Playlists (合集与视频列表)

    @ViewBuilder
    private var playlistsSection: some View {
        if let playlist = selectedPlaylist, let playlistFeed {
            VStack(spacing: 0) {
                playlistDetailBar(playlist: playlist, presenter: playlistFeed)
                VideoGridView(presenter: playlistFeed, onSelect: onSelect)
                    .id(ObjectIdentifier(playlistFeed))
            }
            .transition(.twinContent)
        } else if playlistsLoading && playlists.isEmpty {
            TwinSkeletonGrid(count: 8)
        } else if let playlistsError, playlists.isEmpty {
            VStack {
                Spacer()
                TwinEmptyState(
                    systemImage: "exclamationmark.triangle",
                    message: playlistsError,
                    actionTitle: "重试"
                ) {
                    Task { await loadPlaylists(reset: true) }
                }
                Spacer()
            }
        } else if playlistsLoaded && playlists.isEmpty {
            VStack {
                Spacer()
                TwinEmptyState(
                    systemImage: "rectangle.stack",
                    message: "TA 还没有创建合集或视频列表"
                )
                Spacer()
            }
        } else {
            ScrollView {
                LazyVGrid(columns: playlistColumns, alignment: .leading, spacing: TwinSpacing.grid + 8) {
                    ForEach(playlists) { playlist in
                        Button {
                            openPlaylist(playlist)
                        } label: {
                            SpacePlaylistCard(playlist: playlist)
                        }
                        .buttonStyle(.twinCard)
                        .onAppear {
                            if playlist.id == playlists.last?.id, playlistsHasNext, !playlistsLoading {
                                Task { await loadPlaylists(reset: false) }
                            }
                        }
                    }
                }
                .padding(.horizontal, TwinSpacing.page)
                .padding(.top, TwinSpacing.s)
                .padding(.bottom, TwinSpacing.xl)

                if playlistsLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.bottom, TwinSpacing.l)
                }
            }
            .twinScrollEdge()
        }
    }

    private func playlistDetailBar(playlist: SpacePlaylist, presenter: FeedPresenter) -> some View {
        HStack(spacing: TwinSpacing.m) {
            Button {
                withAnimation(TwinMotion.quick) {
                    selectedPlaylist = nil
                    playlistFeed = nil
                }
            } label: {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: TwinFont.Size.caption, weight: .bold))
                    Text("全部播单")
                        .font(TwinFont.subTab)
                }
                .foregroundStyle(TwinTheme.textStrong)
                .padding(.horizontal, TwinSpacing.m)
                .frame(height: 30)
                .twinGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(.twinPress)

            Text(playlist.kind.badgeTitle)
                .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                .foregroundStyle(TwinTheme.bilibiliText)
                .padding(.horizontal, TwinSpacing.s)
                .frame(height: 22)
                .twinCapsule(.tinted(TwinTheme.bilibili))

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.title)
                    .font(TwinFont.sectionTitle)
                    .lineLimit(1)
                Text("共 \(playlist.total) 个视频")
                    .font(TwinFont.caption)
                    .foregroundStyle(TwinTheme.fontGrey)
                    .monospacedDigit()
            }

            Spacer()

            Button {
                playAll(in: playlist, presenter: presenter)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                    Text("播放全部")
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                }
                .foregroundStyle(TwinTheme.bilibiliText)
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(height: 30)
                .twinSpecularGlass(
                    in: Capsule(),
                    accent: TwinTheme.bilibili,
                    hovered: playAllHovered,
                    interactive: true,
                    onMedia: false
                )
                .overlay {
                    Capsule()
                        .strokeBorder(TwinTheme.bilibili.opacity(0.38), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .onHover { playAllHovered = $0 }
            .disabled(presenter.items.isEmpty)
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.s)
        .padding(.bottom, TwinSpacing.s)
    }

    // MARK: - Actions

    private func resetPlaylists() {
        playlists = []
        playlistsLoaded = false
        playlistsLoading = false
        playlistsPage = 0
        playlistsHasNext = true
        playlistsError = nil
        selectedPlaylist = nil
        playlistFeed = nil
    }

    private func loadPlaylists(reset: Bool) async {
        guard !playlistsLoading else { return }
        playlistsLoading = true
        if reset {
            playlistsError = nil
            playlistsPage = 0
            playlistsHasNext = true
        }
        defer { playlistsLoading = false }
        let nextPage = reset ? 1 : playlistsPage + 1
        do {
            let result = try await BiliAPI.getSpacePlaylists(mid: mid, page: nextPage)
            guard !Task.isCancelled else { return }
            if reset {
                playlists = result.items
            } else {
                let existing = Set(playlists.map(\.id))
                playlists.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            }
            playlistsPage = nextPage
            playlistsHasNext = result.hasNext
            playlistsLoaded = true
        } catch {
            guard !error.isCancellation else { return }
            playlistsError = error.twinUserMessage
            if !playlists.isEmpty {
                toasts.show(error.twinUserMessage, kind: .error)
            }
        }
    }

    private func openPlaylist(_ playlist: SpacePlaylist) {
        withAnimation(TwinMotion.quick) {
            selectedPlaylist = playlist
            playlistFeed = .spacePlaylist(playlist)
        }
    }

    private func playAll(in playlist: SpacePlaylist, presenter: FeedPresenter) {
        let cards = presenter.items.filter { !$0.isAd }
        guard let firstCard = cards.first else { return }
        let queueItems = cards.compactMap { PlayQueueItem(card: $0) }
        guard let firstQueued = queueItems.first else {
            onSelect(firstCard)
            return
        }
        PlayQueueStore.shared.clear()
        for item in queueItems {
            PlayQueueStore.shared.append(item)
        }
        PlayQueueStore.shared.markPlaying(kind: firstQueued.kind)
        toasts.show("已将「\(playlist.title)」的 \(queueItems.count) 个视频加入播放清单", kind: .success)
        onSelect(firstCard)
    }

    private func copyProfileLink() {
        guard let url = profileURL?.absoluteString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        toasts.show("已复制 UP 主空间链接", kind: .success)
    }

    private func toggleFollow() {
        guard account.isLoggedIn else { toasts.show("请先在“我的”页面登录"); return }
        let target = !following
        following = target
        Task {
            do {
                try await BiliAPI.follow(mid: mid, target)
                toasts.show(target ? "已关注" : "已取消关注", kind: .success)
            } catch {
                following = !target
                toasts.show(error: error)
            }
        }
    }
}

/// 播单（合集 / 视频列表）网格卡片。
private struct SpacePlaylistCard: View {
    let playlist: SpacePlaylist
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.s) {
            TwinTheme.placeholder
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let coverURL = BiliImage.url(playlist.cover, BiliImage.horizontalExt) {
                        RemoteImage(url: coverURL, width: 340)
                    } else {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(TwinTheme.fontGrey.opacity(0.45))
                    }
                }
                .overlay {
                    // 底部柔和压暗，衬托视频数量胶囊
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.42)],
                        startPoint: UnitPoint(x: 0.5, y: 0.55),
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    Text(playlist.kind.badgeTitle)
                        .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .padding(.horizontal, TwinSpacing.s)
                        .padding(.vertical, 3)
                        .twinSpecularGlass(
                            in: Capsule(),
                            accent: TwinTheme.bilibili,
                            onMedia: true
                        )
                        .padding(TwinSpacing.s)
                }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: TwinSpacing.xs) {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                        Text("\(playlist.total) 个视频")
                            .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .padding(.horizontal, TwinSpacing.s)
                    .padding(.vertical, 3)
                    .twinSpecularGlass(in: Capsule(), onMedia: true)
                    .padding(TwinSpacing.s)
                }
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous)
                        .strokeBorder(
                            hovered ? TwinTheme.bilibili.opacity(0.45) : TwinTheme.hairline,
                            lineWidth: hovered ? 1.0 : 0.5
                        )
                        .allowsHitTesting(false)
                }
                .twinShadow(.card, active: hovered)

            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Text(playlist.title)
                    .font(TwinFont.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !playlist.description.isEmpty {
                    Text(playlist.description)
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                        .lineLimit(1)
                } else if playlist.mtime > 0 {
                    Text("更新于 \(TwinFormat.sec2date(playlist.mtime))")
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(TwinMotion.hover, value: hovered)
    }
}
