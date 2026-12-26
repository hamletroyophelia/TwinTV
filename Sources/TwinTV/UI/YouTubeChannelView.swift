import AppKit
import SwiftUI

/// 打开 YouTube 频道主页的路由参数与环境动作（对应 B 站的 `OpenUpSpaceAction`）。
struct YouTubeChannelRoute: Equatable, Hashable, Sendable {
    var id: String
    var name: String = ""
    var avatar: String = ""
    var subscribers: String = ""
}

struct OpenYouTubeChannelAction: Sendable {
    var action: @MainActor (YouTubeChannelRoute) -> Void = { _ in }
    @MainActor func callAsFunction(_ route: YouTubeChannelRoute) {
        if !route.id.isEmpty { action(route) }
    }
}

extension EnvironmentValues {
    @Entry var openYouTubeChannel = OpenYouTubeChannelAction()
}

/// YouTube 独立频道主页（与 B 站 `UpSpaceView` 对齐）：
/// 顶部展示频道横幅、头像、名称、Handle、订阅数与视频数、可展开简介与本机关注按钮，下方展示视频、播单与社区帖子入口。
struct YouTubeChannelView: View {
    enum Tab: String, CaseIterable, Hashable {
        case videos, playlists, posts
        var title: String {
            switch self {
            case .videos: "视频"
            case .playlists: "播单"
            case .posts: "帖子"
            }
        }
    }

    let route: YouTubeChannelRoute
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void

    @State private var info: YouTubeChannelInfo?
    @State private var tab: Tab = .videos
    @State private var feed: FeedPresenter?
    @State private var account = YouTubeAccount.shared
    @State private var playlists: [YouTubePlaylist] = []
    @State private var playlistsLoaded = false
    @State private var playlistsLoading = false
    @State private var playlistsContinuation: String?
    @State private var playlistsError: String?
    @State private var selectedPlaylist: YouTubePlaylist?
    @State private var playlistFeed: FeedPresenter?
    @State private var playAllHovered = false
    @State private var playlistRequest = 0
    private var subscribed: Bool { YouTubeLibrary.shared.contains(route.id, in: .channels) }
    @State private var toggling = false
    @State private var toasts = TwinToastState()

    private let playlistColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 330), spacing: TwinSpacing.grid, alignment: .top)
    ]

    private var displayName: String {
        let n = info?.name ?? ""
        return n.isEmpty ? (route.name.isEmpty ? "YouTube 频道" : route.name) : n
    }

    private var displayAvatar: String {
        let a = info?.avatar ?? ""
        return a.isEmpty ? route.avatar : a
    }

    private var displaySubscribers: String {
        let s = info?.subscribers ?? ""
        return s.isEmpty ? route.subscribers : s
    }

    private var profileURL: URL? {
        URL(string: "https://www.youtube.com/channel/\(route.id)")
    }

    private var stats: [CreatorProfileStat] {
        var result: [CreatorProfileStat] = []
        if !displaySubscribers.isEmpty {
            result.append(CreatorProfileStat(id: "subscribers", value: displaySubscribers))
        }
        if let videoCount = info?.videoCount, !videoCount.isEmpty {
            result.append(CreatorProfileStat(id: "videos", value: videoCount))
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            CreatorProfileHeader(
                accent: TwinTheme.youtube,
                platformLabel: "YouTube",
                bannerURL: (info?.banner).flatMap { $0.isEmpty ? nil : URL(string: $0) },
                avatarURL: displayAvatar.isEmpty ? nil : URL(string: displayAvatar),
                name: displayName,
                handle: info?.handle ?? "",
                bio: info?.description ?? "",
                stats: stats,
                isFollowing: subscribed,
                followTitle: subscribed ? "已在本机关注" : "本机关注",
                followDisabled: toggling,
                profileURL: profileURL,
                onClose: onClose,
                onToggleFollow: toggleSubscribe,
                onCopyLink: copyChannelLink
            )

            HStack(spacing: TwinSpacing.m) {
                TwinTabBar(
                    tabs: Tab.allCases,
                    selection: $tab,
                    title: \.title,
                    compact: true,
                    accent: TwinTheme.youtube
                )
                Spacer()
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.bottom, TwinSpacing.sPlus)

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
        .task(id: "\(route.id)|\(account.sessionVersion)") {
            feed?.cancel()
            info = nil
            feed = .youtubeBrowse(route.id, params: YouTubeAPI.channelVideosParams)
            resetPlaylists()
            if tab == .playlists, account.dataAvailable { await loadPlaylists(reset: true) }
            do {
                let fetched = try await YouTubeAPI.channelInfo(route.id)
                guard !Task.isCancelled else { return }
                info = fetched
            } catch {
                // 视频网格已负责错误和重试。头部可用传入的频道名继续浏览。
                return
            }
        }
        .onDisappear {
            feed?.cancel()
            playlistFeed?.cancel()
            playlistRequest += 1
        }
        .task(id: tab) {
            if tab == .playlists, account.dataAvailable, !playlistsLoaded, feed != nil {
                await loadPlaylists(reset: true)
            }
        }
    }

    @ViewBuilder
    private var contentArea: some View {
        switch tab {
        case .videos:
            if let feed {
                VideoGridView(presenter: feed, onSelect: onSelect)
                    .id(ObjectIdentifier(feed))
            } else {
                Spacer()
            }
        case .playlists:
            if account.dataAvailable {
                playlistsSection
            } else {
                YouTubeAccessNotice(message: "查看频道播单需要连接 YouTube Data API。", path: "channel/\(route.id)/playlists")
            }
        case .posts:
            YouTubeAccessNotice(message: "社区帖子和回复请前往频道的帖子页查看。", path: "channel/\(route.id)/posts", offersSetup: false)
        }
    }

    // MARK: - Playlists (播单)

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
                    message: "该频道暂无公开播单"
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
                            YouTubePlaylistCard(playlist: playlist)
                        }
                        .buttonStyle(.twinCard)
                        .onAppear {
                            if playlist.id == playlists.last?.id, playlistsContinuation != nil, !playlistsLoading, playlistsError == nil {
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
                } else if let playlistsError {
                    TwinEmptyState(message: playlistsError, actionTitle: "重试") { Task { await loadPlaylists(reset: false) } }
                } else if playlistsContinuation != nil {
                    Button("加载更多播单") { Task { await loadPlaylists(reset: false) } }.padding(.bottom, TwinSpacing.l)
                }
            }
            .twinScrollEdge()
        }
    }

    private func playlistDetailBar(playlist: YouTubePlaylist, presenter: FeedPresenter) -> some View {
        HStack(spacing: TwinSpacing.m) {
            Button {
                withAnimation(TwinMotion.quick) {
                    selectedPlaylist = nil
                    playlistFeed?.cancel()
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

            Text("播单")
                .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                .foregroundStyle(TwinTheme.youtubeText)
                .padding(.horizontal, TwinSpacing.s)
                .frame(height: 22)
                .twinCapsule(.tinted(TwinTheme.youtube))

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.title.isEmpty ? "播单详情" : playlist.title)
                    .font(TwinFont.sectionTitle)
                    .lineLimit(1)
                if !playlist.videoCountText.isEmpty {
                    Text(playlist.videoCountText)
                        .font(TwinFont.caption)
                        .foregroundStyle(TwinTheme.fontGrey)
                        .monospacedDigit()
                }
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
                .foregroundStyle(TwinTheme.youtubeText)
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(height: 30)
                .twinSpecularGlass(
                    in: Capsule(),
                    accent: TwinTheme.youtube,
                    hovered: playAllHovered,
                    interactive: true,
                    onMedia: false
                )
                .overlay {
                    Capsule()
                        .strokeBorder(TwinTheme.youtube.opacity(0.38), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .onHover { playAllHovered = $0 }
            .disabled(presenter.state == .loading || presenter.isRefreshing)
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.s)
        .padding(.bottom, TwinSpacing.s)
    }

    // MARK: - Actions

    private func resetPlaylists() {
        playlistRequest += 1
        playlistFeed?.cancel()
        playlists = []
        playlistsLoaded = false
        playlistsLoading = false
        playlistsContinuation = nil
        playlistsError = nil
        selectedPlaylist = nil
        playlistFeed = nil
    }

    private func loadPlaylists(reset: Bool) async {
        guard !playlistsLoading else { return }
        if !reset, playlistsContinuation == nil { return }
        playlistRequest += 1
        let request = playlistRequest
        let session = account.sessionVersion
        playlistsLoading = true
        playlistsError = nil
        defer { if request == playlistRequest { playlistsLoading = false } }
        let token = reset ? nil : playlistsContinuation
        do {
            let result = try await YouTubeAPI.channelPlaylists(route.id, continuation: token)
            guard !Task.isCancelled, request == playlistRequest, session == account.sessionVersion else { return }
            if let token, result.continuation == token {
                throw BiliError(message: "频道返回了重复页面，请稍后再试。", code: -1)
            }
            if reset { playlists = [] }
            var existing = Set(playlists.map(\.id))
            playlists.append(contentsOf: result.items.filter { existing.insert($0.id).inserted })
            playlistsContinuation = result.continuation
            playlistsLoaded = true
        } catch {
            guard !error.isCancellation, request == playlistRequest, session == account.sessionVersion else { return }
            playlistsError = error.twinUserMessage
        }
    }

    private func openPlaylist(_ playlist: YouTubePlaylist) {
        let presenter = FeedPresenter.playlist(.youtube(playlist.id))
        withAnimation(TwinMotion.quick) {
            selectedPlaylist = playlist
            playlistFeed = presenter
        }
    }

    private func playAll(in playlist: YouTubePlaylist, presenter: FeedPresenter) {
        let queue = PlayQueueStore.shared
        guard let first = queue.startPlaylist(presenter.items, next: presenter.playlistNext) else {
            toasts.show("没有可播放的视频，原清单已保留", kind: .error)
            return
        }
        let message = queue.filling ? "正在加载「\(playlist.title)」的后续视频" : "已加入 \(queue.items.count) 个视频"
        toasts.show(message, kind: .success)
        onSelect(first)
    }

    private func copyChannelLink() {
        guard let url = profileURL?.absoluteString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        toasts.show("已复制频道链接", kind: .success)
    }

    private func toggleSubscribe() {
        guard !toggling else { return }
        let next = !subscribed
        let session = account.sessionVersion
        toggling = true
        Task {
            defer { toggling = false }
            guard account.sessionVersion == session else { return }
            do {
                try await YouTubeAPI.setSubscribed(channelID: route.id, subscribe: next)
                toasts.show(next ? "已在本机关注频道" : "已取消本机关注", kind: .success)
            } catch {
                if !error.isCancellation {
                    toasts.show(error.twinUserMessage, kind: .error)
                }
            }
        }
    }
}

/// YouTube 频道播单网格卡片（对齐 `UpSpaceView` 的 `SpacePlaylistCard` 16:9 质感）。
private struct YouTubePlaylistCard: View {
    let playlist: YouTubePlaylist
    @State private var hovered = false

    private var subtitle: String {
        if !playlist.updatedText.isEmpty { return playlist.updatedText }
        return playlist.channelName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.s) {
            TwinTheme.placeholder
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if !playlist.cover.isEmpty, let coverURL = URL(string: playlist.cover) {
                        RemoteImage(url: coverURL, width: 340)
                    } else {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(TwinTheme.fontGrey.opacity(0.45))
                    }
                }
                .overlay {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.42)],
                        startPoint: UnitPoint(x: 0.5, y: 0.55),
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    Text("播单")
                        .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .padding(.horizontal, TwinSpacing.s)
                        .padding(.vertical, 3)
                        .twinSpecularGlass(
                            in: Capsule(),
                            accent: TwinTheme.youtube,
                            onMedia: true
                        )
                        .padding(TwinSpacing.s)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !playlist.videoCountText.isEmpty {
                        HStack(spacing: TwinSpacing.xs) {
                            Image(systemName: "rectangle.stack.fill")
                                .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                            Text(playlist.videoCountText)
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
                }
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous)
                        .strokeBorder(
                            hovered ? TwinTheme.youtube.opacity(0.45) : TwinTheme.hairline,
                            lineWidth: hovered ? 1.0 : 0.5
                        )
                        .allowsHitTesting(false)
                }
                .twinShadow(.card, active: hovered)

            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Text(playlist.title.isEmpty ? "未命名播单" : playlist.title)
                    .font(TwinFont.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(TwinMotion.hover, value: hovered)
    }
}
