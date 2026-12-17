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
/// 顶部展示频道头像、名称、订阅数、简介与原生应用内订阅按钮，下方展示完整分页投稿网格。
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
        return n.isEmpty ? route.name : n
    }

    private var displayAvatar: String {
        let a = info?.avatar ?? ""
        return a.isEmpty ? route.avatar : a
    }

    private var displaySubscribers: String {
        let s = info?.subscribers ?? ""
        return s.isEmpty ? route.subscribers : s
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack {
                TwinTabBar(tabs: Tab.allCases, selection: $tab, title: \.title, compact: true, accent: TwinTheme.youtube)
                Spacer()
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.bottom, TwinSpacing.s)
            if tab == .videos {
                if let feed {
                    VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
                } else {
                    Spacer()
                }
            } else if let postFeed {
                CommunityPostFeedView(
                    presenter: postFeed,
                    onSelectVideo: onSelect,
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

    private var header: some View {
        HStack(alignment: .center, spacing: TwinSpacing.l) {
            TwinBackButton(action: onClose)
            RemoteImage(url: URL(string: displayAvatar), width: 128)
                .background(TwinTheme.placeholder)
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(TwinTheme.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(displayName.isEmpty ? "YouTube 频道" : displayName)
                    .font(TwinFont.pageTitle)
                    .lineLimit(1)
                if !displaySubscribers.isEmpty {
                    Text(displaySubscribers)
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                }
                if let desc = info?.description, !desc.isEmpty {
                    Text(desc)
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 16)
            Button {
                toggleSubscribe()
            } label: {
                Text(subscribed ? "已订阅" : "+ 订阅")
                    .font(.system(size: TwinFont.Size.body, weight: .semibold))
                    .foregroundStyle(subscribed ? TwinTheme.fontGrey : TwinTheme.youtubeText)
                    .padding(.horizontal, 18)
                    .frame(height: 32)
                    .twinCapsule(subscribed ? .neutral : .tinted(TwinTheme.youtube))
                    .overlay {
                        if !subscribed {
                            Capsule().strokeBorder(TwinTheme.youtube.opacity(0.35), lineWidth: 0.75)
                        }
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .disabled(toggling)
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.mPlus)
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
                toasts.show(next ? "已订阅频道" : "已取消订阅")
            } catch {
                subscribed = !next
                if !error.isCancellation {
                    toasts.show(error.twinUserMessage, kind: .error)
                }
            }
        }
    }
}
