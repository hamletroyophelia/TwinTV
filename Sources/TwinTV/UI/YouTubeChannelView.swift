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
/// 顶部展示频道横幅、头像、名称、Handle、订阅数与视频数、可展开简介与原生应用内订阅按钮，下方展示视频网格与社区帖子。
struct YouTubeChannelView: View {
    enum Tab: CaseIterable, Hashable {
        case videos, posts
        var title: String { self == .videos ? "视频" : "帖子" }
    }

    let route: YouTubeChannelRoute
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void

    @State private var info: YouTubeChannelInfo?
    @State private var tab: Tab = .videos
    @State private var feed: FeedPresenter?
    @State private var postFeed: CommunityPostPresenter?
    @State private var subscribed = false
    @State private var toggling = false
    @State private var toasts = TwinToastState()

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

            if tab == .videos {
                if let feed {
                    VideoGridView(presenter: feed, onSelect: onSelect)
                        .id(ObjectIdentifier(feed))
                } else {
                    Spacer()
                }
            } else if let postFeed {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TwinTheme.background)
        .twinToast(toasts)
        .task(id: route.id) {
            feed = .youtubeBrowse(route.id, params: YouTubeAPI.channelVideosParams)
            postFeed = .youtubeChannel(route.id)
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
