import Observation
import SwiftUI

/// 双平台图文帖子流的状态管理（支持下拉/⌘R 刷新、触底自动分页、取消旧请求）。
@MainActor
@Observable
final class CommunityPostPresenter {
    enum State: Equatable {
        case idle, loading, loaded, error(String)
    }

    private(set) var items: [CommunityPost] = []
    private(set) var state: State = .idle
    private(set) var isRefreshing = false
    private(set) var reachedEnd = false
    private(set) var refreshCount = 0

    private var cursor: String?
    private var loading = false
    private var activeTask: Task<Void, Never>?
    private let fetcher: @Sendable (_ cursor: String?) async throws -> CommunityPostPage

    init(fetcher: @escaping @Sendable (_ cursor: String?) async throws -> CommunityPostPage) {
        self.fetcher = fetcher
    }

    static func bilibili(hostMid: UInt64? = nil) -> CommunityPostPresenter {
        CommunityPostPresenter { cursor in
            try await BiliAPI.getDynamicPosts(hostMid: hostMid, offset: cursor ?? "")
        }
    }

    static func youtubeFeed() -> CommunityPostPresenter {
        CommunityPostPresenter { cursor in
            try await YouTubeAPI.feedCommunityPosts(continuation: cursor)
        }
    }

    static func youtubeChannel(_ channelID: String) -> CommunityPostPresenter {
        CommunityPostPresenter { cursor in
            try await YouTubeAPI.channelPosts(channelID: channelID, continuation: cursor)
        }
    }

    func loadIfNeeded() {
        guard state == .idle else { return }
        requestData(refresh: true)
    }

    func requestData(refresh: Bool) {
        if refresh {
            activeTask?.cancel()
            loading = false
            reachedEnd = false
        } else if loading || reachedEnd {
            return
        }
        loading = true
        if refresh {
            isRefreshing = true
            if items.isEmpty { state = .loading }
        }
        let targetCursor = refresh ? nil : cursor
        let fetcher = self.fetcher
        activeTask = Task { [weak self] in
            defer {
                if let self {
                    self.loading = false
                    self.isRefreshing = false
                }
            }
            do {
                let page = try await fetcher(targetCursor)
                guard let self, !Task.isCancelled else { return }
                if refresh {
                    self.items = page.items
                    self.refreshCount += 1
                } else {
                    let existing = Set(self.items.map(\.id))
                    self.items.append(contentsOf: page.items.filter { !existing.contains($0.id) })
                }
                self.cursor = page.nextCursor
                self.reachedEnd = !page.hasMore || page.nextCursor == nil
                self.state = .loaded
            } catch {
                guard let self, !error.isCancellation else { return }
                self.state = .error(error.twinUserMessage)
            }
        }
    }

    func loadMoreIfNeeded(currentID: String) {
        guard !loading, !reachedEnd else { return }
        if items.suffix(4).contains(where: { $0.id == currentID }) {
            requestData(refresh: false)
        }
    }
}

/// B 站与 YouTube 共用的原生图文帖子浏览页：居中信息流卡片、1–9 图自适应网格（点开进原生大图查看器）、
/// 转发引用、投票选项、内嵌视频一键播放、以及自动避让小窗的刷新按钮。
struct CommunityPostFeedView: View {
    let presenter: CommunityPostPresenter
    let onSelectVideo: (VideoCardItem) -> Void
    var topPadding: CGFloat = TwinSpacing.s
    var emptyMessage: String = "暂无图文帖子"

    @Environment(\.openImages) private var openImages
    @Environment(\.openUpSpace) private var openUpSpace
    @Environment(\.openYouTubeChannel) private var openYouTubeChannel
    @Environment(\.miniPlayerRefreshLift) private var miniPlayerRefreshLift
    @State private var selectedPost: CommunityPost?

    private static let topID = "post-feed-top"

    var body: some View {
        ZStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Color.clear.frame(height: 0).id(Self.topID)
                    LazyVStack(spacing: TwinSpacing.mPlus) {
                        ForEach(presenter.items) { post in
                            postCard(post)
                                .onAppear { presenter.loadMoreIfNeeded(currentID: post.id) }
                        }
                    }
                    .frame(maxWidth: 680)
                    .padding(.horizontal, TwinSpacing.page)
                    .padding(.top, topPadding)
                    .padding(.bottom, TwinSpacing.l)
                    .frame(maxWidth: .infinity)

                    footer
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 32)
                }
                .twinScrollEdge()
                .onChange(of: presenter.refreshCount) {
                    withAnimation(TwinMotion.standard) { proxy.scrollTo(Self.topID, anchor: .top) }
                }
            }
            .overlay { placeholder }
            .overlay(alignment: .bottomTrailing) {
                if selectedPost == nil { refreshButton }
            }

            if let post = selectedPost {
                CommunityPostDetailView(post: post, onSelectVideo: onSelectVideo) {
                    withAnimation(TwinMotion.quick) { selectedPost = nil }
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
                .zIndex(2)
            }
        }
        .task(id: ObjectIdentifier(presenter)) { presenter.loadIfNeeded() }
    }

    private func postCard(_ post: CommunityPost) -> some View {
        let accent = post.platform == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube
        return VStack(alignment: .leading, spacing: TwinSpacing.m) {
            HStack(spacing: TwinSpacing.sPlus) {
                Button { openAuthor(post) } label: {
                    RemoteImage(url: post.authorAvatar, width: 80)
                        .background(TwinTheme.placeholder)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Button { openAuthor(post) } label: {
                        Text(post.authorName.isEmpty ? "未知作者" : post.authorName)
                            .font(.system(size: TwinFont.Size.body, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    if !post.pubTimeText.isEmpty {
                        Text(post.pubTimeText)
                            .font(TwinFont.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(post.platform.name)
                    .font(.system(size: TwinFont.Size.micro, weight: .semibold))
                    .foregroundStyle(TwinTheme.text(for: accent))
                    .padding(.horizontal, TwinSpacing.s)
                    .frame(height: 20)
                    .twinCapsule(.tinted(accent))
            }

            if !post.text.isEmpty {
                Text(post.text)
                    .font(TwinFont.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !post.images.isEmpty {
                imageGrid(post.images)
            }

            if !post.pollChoices.isEmpty {
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    ForEach(Array(post.pollChoices.enumerated()), id: \.offset) { _, choice in
                        HStack(spacing: TwinSpacing.s) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.system(size: TwinFont.Size.caption))
                                .foregroundStyle(.secondary)
                            Text(choice).font(TwinFont.small)
                            Spacer()
                        }
                        .padding(.horizontal, TwinSpacing.m)
                        .padding(.vertical, TwinSpacing.s)
                        .twinSurface(radius: TwinRadius.cover, border: true)
                    }
                }
            }

            if let quoted = post.quoted {
                VStack(alignment: .leading, spacing: TwinSpacing.s) {
                    if !quoted.authorName.isEmpty {
                        Text("@\(quoted.authorName)")
                            .font(.system(size: TwinFont.Size.small, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    if !quoted.text.isEmpty {
                        Text(quoted.text)
                            .font(TwinFont.small)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .lineLimit(6)
                    }
                    if !quoted.images.isEmpty {
                        imageGrid(quoted.images)
                    }
                }
                .padding(TwinSpacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .twinSurface(radius: TwinRadius.cover, border: true)
            }

            if let video = post.videoAttachment {
                Button { onSelectVideo(video) } label: {
                    HStack(spacing: TwinSpacing.m) {
                        RemoteImage(url: video.cover, width: 240)
                            .background(TwinTheme.placeholder)
                            .frame(width: 140, height: 79)
                            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                            Text(video.title)
                                .font(.system(size: TwinFont.Size.body, weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if !video.rightBottomBadge.isEmpty {
                                Text(video.rightBottomBadge)
                                    .font(TwinFont.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(TwinTheme.text(for: accent))
                    }
                    .padding(TwinSpacing.s)
                    .twinSurface(radius: TwinRadius.cover, border: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.twinPress)
            }

            HStack(spacing: TwinSpacing.l) {
                if !post.likeText.isEmpty {
                    Label(post.likeText, systemImage: "hand.thumbsup")
                }
                Button {
                    withAnimation(TwinMotion.quick) { selectedPost = post }
                } label: {
                    Label(post.commentText.isEmpty ? "评论" : post.commentText, systemImage: "bubble.right")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !post.forwardText.isEmpty {
                    Label(post.forwardText, systemImage: "arrowshape.turn.up.right")
                }
                Spacer()
                Button {
                    withAnimation(TwinMotion.quick) { selectedPost = post }
                } label: {
                    HStack(spacing: TwinSpacing.xs) {
                        Text("查看详情")
                        Image(systemName: "chevron.right")
                            .font(.system(size: TwinFont.Size.micro, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .font(TwinFont.meta)
            .foregroundStyle(.secondary)
        }
        .padding(TwinSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .twinSurface(radius: TwinRadius.card, border: true)
        .contentShape(RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
        .onTapGesture {
            withAnimation(TwinMotion.quick) { selectedPost = post }
        }
    }

    @ViewBuilder
    private func imageGrid(_ urls: [URL]) -> some View {
        if urls.count == 1, let first = urls.first {
            Button { openImages(urls, 0) } label: {
                RemoteImage(url: first, contentMode: .fill, width: 640)
                    .background(TwinTheme.placeholder)
                    .frame(maxWidth: 460)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            }
            .buttonStyle(.twinPress)
        } else {
            let cols = (urls.count == 2 || urls.count == 4) ? 2 : 3
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: TwinSpacing.s), count: cols)
            LazyVGrid(columns: gridColumns, spacing: TwinSpacing.s) {
                ForEach(Array(urls.prefix(9).enumerated()), id: \.offset) { idx, url in
                    Button { openImages(urls, idx) } label: {
                        RemoteImage(url: url, contentMode: .fill, width: 320)
                            .background(TwinTheme.placeholder)
                            .frame(height: cols == 2 ? 180 : 145)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    }
                    .buttonStyle(.twinPress)
                }
            }
        }
    }

    private func openAuthor(_ post: CommunityPost) {
        guard !post.authorID.isEmpty else { return }
        switch post.platform {
        case .bilibili:
            if let mid = UInt64(post.authorID), mid > 0 { openUpSpace(mid) }
        case .youtube:
            openYouTubeChannel(YouTubeChannelRoute(
                id: post.authorID,
                name: post.authorName,
                avatar: post.authorAvatar?.absoluteString ?? ""))
        }
    }

    private var refreshButton: some View {
        Button { presenter.requestData(refresh: true) } label: {
            Image(systemName: "arrow.clockwise").font(TwinFont.sectionTitle)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: presenter.isRefreshing)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.twinPress)
        .twinGlass(in: Circle(), interactive: true)
        .keyboardShortcut("r", modifiers: .command)
        .twinIconLabel(tr("wiliwili/home/common/refresh") + "（⌘R）")
        .padding(TwinSpacing.page)
        .padding(.bottom, miniPlayerRefreshLift)
        .animation(TwinMotion.quick, value: miniPlayerRefreshLift)
        .disabled(presenter.isRefreshing)
    }

    @ViewBuilder
    private var footer: some View {
        if !presenter.items.isEmpty {
            switch presenter.state {
            case .error(let message):
                TwinEmptyState(systemImage: "exclamationmark.triangle", message: message, actionTitle: tr("wiliwili/home/common/refresh")) {
                    presenter.requestData(refresh: false)
                }
            default:
                if presenter.reachedEnd {
                    Text("没有更多帖子了").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if presenter.items.isEmpty {
            switch presenter.state {
            case .idle, .loading:
                ProgressView().controlSize(.regular)
            case .error(let message):
                TwinEmptyState(systemImage: "exclamationmark.triangle", message: message, actionTitle: tr("wiliwili/home/common/refresh")) {
                    presenter.requestData(refresh: true)
                }
            case .loaded:
                TwinEmptyState(systemImage: "photo.on.rectangle.angled", message: emptyMessage)
            }
        }
    }
}
