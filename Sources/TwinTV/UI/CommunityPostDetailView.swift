import SwiftUI

/// 图文帖子详情与评论区。
struct CommunityPostDetailView: View {
    let post: CommunityPost
    let onSelectVideo: (VideoCardItem) -> Void
    let onClose: () -> Void

    @Environment(\.openImages) private var openImages
    @Environment(\.openUpSpace) private var openUpSpace
    @Environment(\.openYouTubeChannel) private var openYouTubeChannel

    @State private var biliComments: CommentsModel?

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
        }
    }

    private func setupComments() {
        biliComments?.cancelAll()
        biliComments = nil
        switch post.commentTarget {
        case .bilibili(let oid, let type):
            biliComments = CommentsModel(oid: oid, type: type)
        case .youtube: break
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
