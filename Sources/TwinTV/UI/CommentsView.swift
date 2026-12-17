import SwiftUI

/// 评论列表，照 wiliwili `video_comment.xml`：头像、昵称（UP 主带标记、大会员粉色昵称）、等级、正文、
/// 时间与属地、点赞数；下方预览几条回复和“共 N 条回复”。顶部可切换“按热度 / 按时间”。
struct CommentsView: View {
    let model: CommentsModel
    @State private var draft = ""
    @State private var replyTarget: CommentsModel.ReplyTarget?
    @State private var sendError: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(model.comments) { comment in
                    CommentRow(comment: comment, model: model, onLike: like) { replyTarget = $0 }
                        .onAppear {
                            if comment.id == model.comments.last?.id { model.loadMore() }
                        }
                    Divider().padding(.leading, 56)
                }
                footer
            }
        }
        .onAppear { if model.comments.isEmpty { model.reload() } }
        // 输入框固定在评论区底部，列表从它上面滚过。
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    /// 点赞一条评论；失败时在输入框下方显示原因。
    private func like(_ comment: Comment) {
        guard AccountModel.shared.isLoggedIn else {
            sendError = "登录后才能点赞（在“我的”页面扫码登录）"
            return
        }
        Task { if let error = await model.toggleLike(comment) { sendError = error } }
    }

    /// 发评论 / 回复。回复某人时上方显示“回复 @名字”，可取消。
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let target = replyTarget {
                HStack(spacing: 6) {
                    Text("回复 @\(target.name)").font(.system(size: TwinFont.Size.caption, weight: .medium)).foregroundStyle(TwinTheme.bilibiliText)
                    Button { replyTarget = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(TwinFont.caption).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.twinPress)
                    .help("取消回复")
                }
            }
            TwinComposer(
                text: $draft, placeholder: replyTarget == nil ? "发一条友善的评论" : "回复 @\(replyTarget?.name ?? "")",
                sending: model.sending, lineLimit: 4
            ) {
                let target = replyTarget
                Task {
                    sendError = await model.post(draft, replyTo: target)
                    if sendError == nil {
                        draft = ""
                        replyTarget = nil
                    }
                }
            }
            if let sendError {
                Text(sendError).font(TwinFont.caption).foregroundStyle(TwinTheme.error).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, TwinSpacing.m)
        .padding(.vertical, TwinSpacing.s)
        .background(TwinTheme.background.opacity(0.75))
        .overlay(alignment: .top) { Rectangle().fill(TwinTheme.hairline).frame(height: 0.5) }
        .animation(TwinMotion.quick, value: replyTarget)
        .onChange(of: draft) { if sendError != nil { sendError = nil } }
    }

    private var header: some View {
        HStack {
            Text("\(tr("wiliwili/player/comment")) \(TwinFormat.num2w(model.total))")
                .font(TwinFont.subTab)
            Spacer()
            Picker("", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
                ForEach(CommentsModel.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
        }
        .padding(.horizontal, TwinSpacing.m)
        .padding(.vertical, TwinSpacing.s)
    }

    @ViewBuilder
    private var footer: some View {
        Group {
            if let error = model.error {
                VStack(spacing: 6) {
                    Text(error).foregroundStyle(TwinTheme.fontGrey)
                    Button(tr("wiliwili/home/common/refresh")) { model.loadMore() }
                }
            } else if model.loading, model.comments.isEmpty {
                // 第一页还没回来：整块骨架；之后翻页时才用小转圈。
                TwinSkeletonList(rows: 5).padding(.horizontal, -16)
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

struct CommentRow: View {
    let comment: Comment
    /// 评论数据（楼中楼的展开状态在里面）；预览用的地方可以不给。
    var model: CommentsModel?
    /// 点赞时调用；nil 时点赞数只显示、不能点。
    var onLike: ((Comment) -> Void)?
    /// 点“回复”时调用；nil 时不显示回复按钮。
    var onReply: ((CommentsModel.ReplyTarget) -> Void)?
    var compact = false
    /// 楼中楼里的一条：所在的楼。
    var root: Comment?
    @Environment(\.openUpSpace) private var openUpSpace
    @Environment(\.openImages) private var openImages

    var body: some View {
        HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
            Button { openUpSpace(UInt64(comment.member.mid) ?? 0) } label: {
                RemoteImage(url: BiliImage.url(comment.member.avatar, BiliImage.faceExt), width: 64)
                    .background(TwinTheme.placeholder)
                    .frame(width: compact ? 24 : 34, height: compact ? 24 : 34)
                    .clipShape(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.twinPress)
            .help("进入 \(comment.member.uname) 的空间")

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: TwinSpacing.xs) {
                    Button { openUpSpace(UInt64(comment.member.mid) ?? 0) } label: {
                        Text(comment.member.uname)
                            .font(TwinFont.label)
                            .foregroundStyle(nameColor)
                    }
                    .buttonStyle(.twinPress)
                    if comment.member.level > 0 {
                        Text("LV\(comment.member.level)")
                            .font(.system(size: TwinFont.Size.nano, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .background(levelColor, in: RoundedRectangle(cornerRadius: TwinRadius.tiny))
                    }
                    if comment.member.isUploader { badge("UP") }
                    if comment.top { badge("置顶") }
                }
                Text(comment.message)
                    .font(TwinFont.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !comment.pictures.isEmpty {
                    // 图片：全部显示（最多 9 张），点击放大查看，可左右翻。
                    FlowLayout(spacing: 6) {
                        ForEach(Array(comment.pictures.prefix(9).enumerated()), id: \.offset) { index, pic in
                            Button {
                                openImages(comment.pictureURLs, index)
                            } label: {
                                RemoteImage(url: BiliImage.url(pic, "@240w_240h_1c.webp"), width: 80)
                                    .background(TwinTheme.placeholder)
                                    .frame(width: 80, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.twinPress)
                            .accessibilityLabel("图片 \(index + 1)，点击放大")
                        }
                    }
                }
                HStack(spacing: TwinSpacing.mPlus) {
                    Text(TwinFormat.sec2date(comment.ctime))
                    if !comment.location.isEmpty { Text(comment.location) }
                    Button {
                        onLike?(comment)
                    } label: {
                        Label(
                            comment.like > 0 ? TwinFormat.num2w(comment.like) : "",
                            systemImage: comment.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup"
                        )
                        .foregroundStyle(comment.isLiked ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                        .contentTransition(.numericText())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.twinPress)
                    .disabled(onLike == nil)
                    .animation(TwinMotion.quick, value: comment.isLiked)
                    .accessibilityLabel(comment.isLiked ? "取消点赞，\(comment.like) 个赞" : "点赞，\(comment.like) 个赞")
                    .help(comment.isLiked ? "取消点赞" : "点赞")
                    if let onReply {
                        Button("回复") {
                            onReply(.init(root: root ?? comment, parent: root == nil ? nil : comment))
                        }
                        .buttonStyle(.twinPress)
                    }
                }
                .font(TwinFont.caption)
                .foregroundStyle(TwinTheme.fontGrey)

                if !compact { replies }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TwinSpacing.m)
        .padding(.vertical, TwinSpacing.sPlus)
    }

    /// 回复区：收起时预览前 3 条 + “共 N 条回复”（点击展开）；展开后是完整的楼中楼，分页加载。
    @ViewBuilder
    private var replies: some View {
        if let model, let thread = model.threads[comment.rpid] {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(thread.replies) { reply in
                    CommentRow(comment: reply, onLike: onLike, onReply: onReply, compact: true, root: comment)
                        .padding(.horizontal, -12)
                }
                HStack(spacing: TwinSpacing.m) {
                    if thread.loading {
                        ProgressView().controlSize(.small)
                    } else if let error = thread.error {
                        Text(error).foregroundStyle(TwinTheme.fontGrey)
                        Button("重试") { model.loadMoreReplies(comment) }.buttonStyle(.twinPress)
                    } else if !thread.isEnd {
                        Button("查看更多回复（\(thread.replies.count) / \(thread.total)）") { model.loadMoreReplies(comment) }
                            .buttonStyle(.twinPress)
                    }
                    Button("收起") { model.toggleThread(comment) }.buttonStyle(.twinPress)
                }
                .font(TwinFont.small)
                .foregroundStyle(TwinTheme.bilibiliText)
                .padding(.top, 6)
            }
            .padding(TwinSpacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.small))
        } else if !comment.replies.isEmpty || comment.rcount > 0 {
            Button {
                model?.toggleThread(comment)
            } label: {
                VStack(alignment: .leading, spacing: TwinSpacing.s) {
                    ForEach(comment.replies.prefix(3)) { reply in
                        (Text(reply.member.uname + "：").foregroundStyle(TwinTheme.fontGrey)
                            + Text(reply.message))
                            .font(TwinFont.small)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Text(comment.subReplyEntryText.isEmpty ? "共 \(comment.rcount) 条回复" : comment.subReplyEntryText)
                        .font(TwinFont.small)
                        .foregroundStyle(TwinTheme.bilibiliText)
                }
                .padding(TwinSpacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.small))
                .contentShape(RoundedRectangle(cornerRadius: TwinRadius.small))
            }
            .buttonStyle(.twinPress)
            .disabled(model == nil)
            .help("展开全部回复")
        }
    }

    private var nameColor: Color {
        comment.member.nicknameColor.isEmpty ? .secondary : TwinTheme.bilibili
    }

    private var levelColor: Color {
        switch comment.member.level {
        case 6...: .red
        case 5: .orange
        case 4: .yellow
        case 3: .green
        default: .gray
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TwinFont.Size.micro, weight: .medium))
            .foregroundStyle(TwinTheme.bilibiliText)
            .padding(.horizontal, 3)
            .overlay(RoundedRectangle(cornerRadius: TwinRadius.tiny).stroke(TwinTheme.bilibili, lineWidth: 0.5))
    }
}
