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
/// 顶部展示频道横幅、头像、名称、Handle、订阅数与视频数、可展开简介与原生应用内订阅按钮，下方展示视频网格、播单与社区帖子。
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
    @State private var postFeed: CommunityPostPresenter?
    @State private var playlists: [YouTubePlaylist] = []
    @State private var playlistsLoaded = false
    @State private var playlistsLoading = false
    @State private var playlistsContinuation: String?
    @State private var playlistsError: String?
    @State private var selectedPlaylist: YouTubePlaylist?
    @State private var playlistFeed: FeedPresenter?
    @State private var playAllHovered = false
    @State private var subscribed = false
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
                followTitle: subscribed ? "已订阅" : "订阅",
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
        .task(id: route.id) {
            feed = .youtubeBrowse(route.id, params: YouTubeAPI.channelVideosParams)
            postFeed = .youtubeChannel(route.id)
            resetPlaylists()
            do {
                let fetched = try await YouTubeAPI.channelInfo(route.id)
                guard !Task.isCancelled else { return }
                info = fetched
                subscribed = fetched.isSubscribed
            } catch {
                guard !error.isCancellation else { return }
                toasts.show(error.twinUserMessage, kind: .error)
            }
        }
        .task(id: "\(route.id)|\(tab.rawValue)") {
            if tab == .playlists, !playlistsLoaded {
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
            playlistsSection
        case .posts:
            if let postFeed {
                CommunityPostFeedView(
                    presenter: postFeed,
                    onSelectVideo: onSelect,
                    topPadding: TwinSpacing.s,
                    emptyMessage: "该频道暂无社区图文帖子"
                )
                .id(ObjectIdentifier(postFeed))
            } else {
                Spacer()
            }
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
                            if playlist.id == playlists.last?.id, playlistsContinuation != nil, !playlistsLoading {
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

    private func playlistDetailBar(playlist: YouTubePlaylist, presenter: FeedPresenter) -> some View {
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
        playlistsContinuation = nil
        playlistsError = nil
        selectedPlaylist = nil
        playlistFeed = nil
    }

    private func loadPlaylists(reset: Bool) async {
        guard !playlistsLoading else { return }
        if !reset, playlistsContinuation == nil { return }
        playlistsLoading = true
        if reset {
            playlistsError = nil
            playlistsContinuation = nil
        }
        defer { playlistsLoading = false }
        let token = reset ? nil : playlistsContinuation
        do {
            let result = try await YouTubeAPI.channelPlaylists(route.id, continuation: token)
            guard !Task.isCancelled else { return }
            if reset {
                playlists = result.items
            } else {
                let existing = Set(playlists.map(\.id))
                playlists.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            }
            playlistsContinuation = result.continuation
            playlistsLoaded = true
        } catch {
            guard !error.isCancellation else { return }
            playlistsError = error.twinUserMessage
            if !playlists.isEmpty {
                toasts.show(error.twinUserMessage, kind: .error)
            }
        }
    }

    private func openPlaylist(_ playlist: YouTubePlaylist) {
        let box = YouTubePlaylistContinuation()
        let playlistID = playlist.id
        let presenter = FeedPresenter(unfiltered: true) { page, _ in
            if page == 1 { await box.set(nil) }
            let result = try await YouTubeAPI.playlistVideos(
                playlistID,
                continuation: page == 1 ? nil : await box.token
            )
            await box.set(result.continuation)
            if page == 1, result.videos.isEmpty {
                throw BiliError(message: result.notice ?? "该播单暂时没有可播放的视频", code: -1)
            }
            return FeedPresenter.FeedPage(
                items: result.videos.map { VideoCardItem(youtube: $0) },
                noMore: result.continuation == nil
            )
        }
        withAnimation(TwinMotion.quick) {
            selectedPlaylist = playlist
            playlistFeed = presenter
        }
    }

    private func playAll(in playlist: YouTubePlaylist, presenter: FeedPresenter) {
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

    private func copyChannelLink() {
        guard let url = profileURL?.absoluteString else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        toasts.show("已复制频道链接", kind: .success)
    }

    private func toggleSubscribe() {
        guard !toggling else { return }
        let next = !subscribed
        subscribed = next
        toggling = true
        Task {
            defer { toggling = false }
            do {
                try await YouTubeAPI.setSubscribed(channelID: route.id, subscribe: next)
                toasts.show(next ? "已订阅频道" : "已取消订阅", kind: .success)
            } catch {
                subscribed = !next
                if !error.isCancellation {
                    toasts.show(error.twinUserMessage, kind: .error)
                }
            }
        }
    }
}

private actor YouTubePlaylistContinuation {
    var token: String?
    func set(_ t: String?) { token = t }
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
