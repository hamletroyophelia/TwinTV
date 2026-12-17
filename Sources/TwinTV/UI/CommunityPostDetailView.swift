import Observation
import SwiftUI

/// YouTube 社区帖子评论区的分页状态管理。
@MainActor
@Observable
final class YouTubePostCommentsModel {
    let postID: String
    let browseID: String?
    let params: String?

    private(set) var comments: [YouTubeComment] = []
    private(set) var countText = ""
    private(set) var loading = false
    private(set) var isEnd = false
    private(set) var error: String?

    private var nextContinuation: String?
    private var nextUseBrowse = false
    private var activeTask: Task<Void, Never>?

    init(postID: String, browseID: String?, params: String?) {
        self.postID = postID
        self.browseID = browseID
        self.params = params
    }

    func reload() {
        activeTask?.cancel()
        comments = []
        countText = ""
        nextContinuation = nil
        nextUseBrowse = false
        isEnd = false
        error = nil
        loadMore()
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        loading = false
    }

    func loadMore() {
        guard !loading, !isEnd else { return }
        loading = true
        error = nil
        let isFirst = comments.isEmpty && nextContinuation == nil
        let token = nextContinuation
        let useBrowse = nextUseBrowse
        let postID = self.postID
        let browseID = self.browseID
        let params = self.params

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            defer { self?.loading = false }
            do {
                let page: YouTubeAPI.PostCommentsPage
                if isFirst {
                    page = try await YouTubeAPI.postCommentsInitial(postID: postID, browseID: browseID, params: params)
                } else if let token {
                    page = try await YouTubeAPI.postCommentsPage(continuation: token, useBrowse: useBrowse)
                } else {
                    self?.isEnd = true
                    return
                }
                guard let self, !Task.isCancelled else { return }
                let existing = Set(self.comments.map(\.id))
                self.comments.append(contentsOf: page.comments.filter { !existing.contains($0.id) })
                if !page.countText.isEmpty { self.countText = page.countText }
                self.nextContinuation = page.nextContinuation
                self.nextUseBrowse = page.nextUseBrowse
                self.isEnd = page.nextContinuation == nil || page.comments.isEmpty
            } catch {
                guard let self, !error.isCancellation else { return }
                self.error = error.twinUserMessage
            }
        }
    }
}

/// 图文帖子详情与评论页：左侧展示完整图文/引用/投票/附带视频，右侧展示原生评论区（B 站支持排序、楼中楼、点赞与发评论；YouTube 支持分页浏览）。
struct CommunityPostDetailView: View {
    let post: CommunityPost
    let onSelectVideo: (VideoCardItem) -> Void
    let onClose: () -> Void

    @Environment(\.openImages) private var openImages
    @Environment(\.openUpSpace) private var openUpSpace
    @Environment(\.openYouTubeChannel) private var openYouTubeChannel

    @State private var biliComments: CommentsModel?
    @State private var ytComments: YouTubePostCommentsModel?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                postContentColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                commentsColumn
                    .frame(width: 420)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TwinTheme.background)
        .overlay {
            Button("") { onClose() }
                .keyboardShortcut(.escape, modifiers: [])
                .hidden()
        }
        .task(id: post.id) { setupComments() }
        .onDisappear {
            biliComments?.cancelAll()
            ytComments?.cancel()
        }
    }

    private func setupComments() {
        biliComments?.cancelAll()
        ytComments?.cancel()
        biliComments = nil
        ytComments = nil
        switch post.commentTarget {
        case .bilibili(let oid, let type):
            biliComments = CommentsModel(oid: oid, type: type)
        case .youtube(let postID, let browseID, let params):
            ytComments = YouTubePostCommentsModel(postID: postID, browseID: browseID, params: params)
        case nil:
            break
        }
    }

    private var topBar: some View {
        let accent = post.platform == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube
        return HStack(spacing: TwinSpacing.m) {
            TwinBackButton(action: onClose)
            Button { openAuthor() } label: {
                HStack(spacing: TwinSpacing.sPlus) {
                    RemoteImage(url: post.authorAvatar, width: 80)
                        .background(TwinTheme.placeholder)
                        .frame(width: 32, height: 32)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(post.authorName.isEmpty ? "未知作者" : post.authorName)
                            .font(.system(size: TwinFont.Size.body, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !post.pubTimeText.isEmpty {
                            Text(post.pubTimeText)
                                .font(TwinFont.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Text(post.platform.name)
                .font(.system(size: TwinFont.Size.micro, weight: .semibold))
                .foregroundStyle(TwinTheme.text(for: accent))
                .padding(.horizontal, TwinSpacing.s)
                .frame(height: 20)
                .twinCapsule(.tinted(accent))
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.vertical, TwinSpacing.m)
    }

    private var postContentColumn: some View {
        let accent = post.platform == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube
        return ScrollView {
            VStack(alignment: .leading, spacing: TwinSpacing.l) {
                if !post.text.isEmpty {
                    Text(post.text)
                        .font(.system(size: TwinFont.Size.body + 1))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !post.images.isEmpty {
                    detailImages(post.images)
                }

                if !post.pollChoices.isEmpty {
                    VStack(alignment: .leading, spacing: TwinSpacing.s) {
                        ForEach(Array(post.pollChoices.enumerated()), id: \.offset) { _, choice in
                            HStack(spacing: TwinSpacing.s) {
                                Image(systemName: "chart.bar.xaxis")
                                    .font(.system(size: TwinFont.Size.caption))
                                    .foregroundStyle(.secondary)
                                Text(choice).font(TwinFont.body)
                                Spacer()
                            }
                            .padding(.horizontal, TwinSpacing.m)
                            .padding(.vertical, TwinSpacing.sPlus)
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
                                .font(TwinFont.body)
                                .foregroundStyle(.secondary)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !quoted.images.isEmpty {
                            detailImages(quoted.images)
                        }
                    }
                    .padding(TwinSpacing.mPlus)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .twinSurface(radius: TwinRadius.cover, border: true)
                }

                if let video = post.videoAttachment {
                    Button { onSelectVideo(video) } label: {
                        HStack(spacing: TwinSpacing.m) {
                            RemoteImage(url: video.cover, width: 280)
                                .background(TwinTheme.placeholder)
                                .frame(width: 160, height: 90)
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
                                .font(.system(size: 24))
                                .foregroundStyle(TwinTheme.text(for: accent))
                        }
                        .padding(TwinSpacing.s)
                        .twinSurface(radius: TwinRadius.cover, border: true)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.twinPress)
                }

                if !post.likeText.isEmpty || !post.commentText.isEmpty || !post.forwardText.isEmpty {
                    HStack(spacing: TwinSpacing.l) {
                        if !post.likeText.isEmpty {
                            Label(post.likeText, systemImage: "hand.thumbsup")
                        }
                        if !post.commentText.isEmpty {
                            Label(post.commentText, systemImage: "bubble.right")
                        }
                        if !post.forwardText.isEmpty {
                            Label(post.forwardText, systemImage: "arrowshape.turn.up.right")
                        }
                    }
                    .font(TwinFont.meta)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(TwinSpacing.page)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .twinScrollEdge()
    }

    @ViewBuilder
    private func detailImages(_ urls: [URL]) -> some View {
        if urls.count == 1, let first = urls.first {
            Button { openImages(urls, 0) } label: {
                RemoteImage(url: first, contentMode: .fit, width: 960)
                    .background(TwinTheme.placeholder)
                    .frame(maxWidth: .infinity, maxHeight: 480)
                    .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            }
            .buttonStyle(.twinPress)
        } else {
            let cols = urls.count == 2 || urls.count == 4 ? 2 : 3
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: TwinSpacing.s), count: cols)
            LazyVGrid(columns: gridColumns, spacing: TwinSpacing.s) {
                ForEach(Array(urls.prefix(9).enumerated()), id: \.offset) { idx, url in
                    Button { openImages(urls, idx) } label: {
                        RemoteImage(url: url, contentMode: .fill, width: 420)
                            .background(TwinTheme.placeholder)
                            .frame(height: cols == 2 ? 220 : 170)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    }
                    .buttonStyle(.twinPress)
                }
            }
        }
    }

    @ViewBuilder
    private var commentsColumn: some View {
        if let biliComments {
            CommentsView(model: biliComments)
                .id(ObjectIdentifier(biliComments))
        } else if let ytComments {
            YouTubePostCommentsView(model: ytComments)
                .id(ObjectIdentifier(ytComments))
        } else {
            TwinEmptyState(systemImage: "bubble.left.and.bubble.right", message: "该帖子暂不支持加载评论")
        }
    }

    private func openAuthor() {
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
}

/// YouTube 社区帖子评论列表视图。
private struct YouTubePostCommentsView: View {
    let model: YouTubePostCommentsModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(model.comments) { comment in
                    commentRow(comment)
                        .onAppear {
                            if comment.id == model.comments.last?.id { model.loadMore() }
                        }
                    Divider().padding(.leading, 56)
                }
                footer
            }
        }
        .onAppear {
            if model.comments.isEmpty, !model.loading, !model.isEnd { model.reload() }
        }
    }

    private var header: some View {
        HStack {
            Text(model.countText.isEmpty ? "评论" : "评论 \(model.countText)")
                .font(TwinFont.subTab)
            Spacer()
            Button { model.reload() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(TwinFont.meta)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.twinPress)
            .disabled(model.loading)
        }
        .padding(.horizontal, TwinSpacing.m)
        .padding(.vertical, TwinSpacing.s)
    }

    private func commentRow(_ c: YouTubeComment) -> some View {
        HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
            RemoteImage(url: URL(string: c.avatar), width: 64)
                .background(TwinTheme.placeholder)
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack(spacing: TwinSpacing.s) {
                    Text(c.author.isEmpty ? "YouTube 用户" : c.author)
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        .lineLimit(1)
                    if !c.published.isEmpty {
                        Text(c.published)
                            .font(TwinFont.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(c.text)
                    .font(TwinFont.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !c.likes.isEmpty || !c.replies.isEmpty {
                    HStack(spacing: TwinSpacing.m) {
                        if !c.likes.isEmpty {
                            Label(c.likes, systemImage: "hand.thumbsup")
                        }
                        if !c.replies.isEmpty {
                            Label(c.replies, systemImage: "bubble.right")
                        }
                    }
                    .font(TwinFont.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TwinSpacing.m)
        .padding(.vertical, TwinSpacing.sPlus)
    }

    @ViewBuilder
    private var footer: some View {
        Group {
            if let error = model.error {
                VStack(spacing: TwinSpacing.xs) {
                    Text(error).foregroundStyle(TwinTheme.fontGrey)
                    Button(tr("wiliwili/home/common/refresh")) { model.loadMore() }
                }
            } else if model.loading, model.comments.isEmpty {
                TwinSkeletonList(rows: 5)
            } else if model.loading {
                ProgressView().controlSize(.small)
            } else if model.isEnd && !model.comments.isEmpty {
                Text("没有更多评论了").foregroundStyle(TwinTheme.fontGrey)
            } else if model.isEnd {
                Text("暂无评论").foregroundStyle(TwinTheme.fontGrey)
            }
        }
        .font(TwinFont.small)
        .frame(maxWidth: .infinity)
        .padding(TwinSpacing.l)
    }
}
