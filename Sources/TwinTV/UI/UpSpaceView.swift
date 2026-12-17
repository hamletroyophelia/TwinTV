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

/// UP 主空间，照 wiliwili `mine_space` / `PlayerActivity` 里的 UP 主页：头像、名字、等级、认证、签名、
/// 粉丝 / 关注 / 获赞 / 投稿数、关注按钮，下方是投稿网格（最新发布 / 最多播放，支持在投稿里搜索）。
struct UpSpaceView: View {
    enum SpaceTab: String, CaseIterable, Hashable {
        case videos, posts
        var title: String { self == .videos ? "投稿" : "图文帖子" }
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
    @State private var following = false
    @State private var toasts = TwinToastState()
    @State private var account = AccountModel.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            if spaceTab == .posts, let postFeed {
                CommunityPostFeedView(
                    presenter: postFeed,
                    onSelectVideo: onSelect,
                    topPadding: TwinSpacing.s,
                    emptyMessage: "TA 还没有发布图文帖子"
                ).id(ObjectIdentifier(postFeed))
            } else if let feed {
                VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TwinTheme.background)
        .twinToast(toasts)
        .task(id: mid) {
            postFeed = .bilibili(hostMid: mid)
            if let p = try? await BiliAPI.getSpaceProfile(mid: mid) {
                profile = p
                following = p.following
            }
        }
        .task(id: "\(mid)|\(order.rawValue)|\(submitted)") {
            feed = .space(mid: mid, order: order, keyword: submitted)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: TwinSpacing.l) {
            TwinBackButton(action: onClose)
            RemoteImage(url: BiliImage.url(profile?.face ?? "", BiliImage.faceExt), width: 128)
                .background(TwinTheme.placeholder)
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .overlay(Circle().stroke(TwinTheme.playerTertiaryText, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: TwinSpacing.s) {
                    Text(profile?.name ?? " ")
                        .font(TwinFont.pageTitle)
                        .foregroundStyle(profile?.isVip == true ? TwinTheme.bilibiliText : .primary)
                        .lineLimit(1)
                    if let level = profile?.level, level > 0 {
                        Text("LV\(level)")
                            .font(.system(size: TwinFont.Size.tiny, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(TwinTheme.fontYellow1, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
                    }
                }
                if let official = profile?.official, !official.isEmpty {
                    Label(official, systemImage: "checkmark.seal.fill")
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontYellow1)
                        .lineLimit(1)
                }
                if let sign = profile?.sign, !sign.isEmpty {
                    Text(sign).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey).lineLimit(2)
                }
                HStack(spacing: 18) {
                    stat("粉丝", profile?.fans)
                    stat("关注", profile?.attention)
                    stat("获赞", profile?.likeCount)
                    stat("投稿", profile?.archiveCount)
                }
            }
            Spacer(minLength: 12)
            followButton
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.mPlus)
    }

    private func stat(_ title: String, _ value: Int?) -> some View {
        HStack(spacing: TwinSpacing.xs) {
            Text(value.map(TwinFormat.num2w) ?? "-").font(.system(size: TwinFont.Size.body, weight: .semibold)).monospacedDigit()
            Text(title).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
        }
    }

    private var followButton: some View {
        Button {
            toggleFollow()
        } label: {
            Text(following ? "已关注" : "+ 关注")
                .font(.system(size: TwinFont.Size.body, weight: .semibold))
                .foregroundStyle(following ? TwinTheme.fontGrey : TwinTheme.bilibiliText)
                .padding(.horizontal, 18)
                .frame(height: 32)
                .twinCapsule(following ? .neutral : .tinted(TwinTheme.bilibili))
                .overlay {
                    if !following {
                        Capsule().strokeBorder(TwinTheme.bilibili.opacity(0.35), lineWidth: 0.75)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.twinPress)
        .help(account.isLoggedIn ? "" : "登录后可以关注")
    }

    private var filterBar: some View {
        HStack(spacing: TwinSpacing.m) {
            TwinTabBar(tabs: SpaceTab.allCases, selection: $spaceTab, title: \.title, compact: true)
            if spaceTab == .videos {
                if submitted.isEmpty {
                    TwinTabBar(tabs: BiliAPI.SpaceOrder.allCases, selection: $order, title: \.title, compact: true)
                } else {
                    HStack(spacing: 6) {
                        Text("投稿中搜索：\(submitted)").font(TwinFont.sectionTitle)
                        Button("清除") { submitted = ""; query = "" }
                            .buttonStyle(.twinPress)
                            .foregroundStyle(TwinTheme.bilibiliText)
                    }
                }
            }
            Spacer()
            if spaceTab == .videos {
                HStack(spacing: TwinSpacing.s) {
                    Image(systemName: "magnifyingglass").font(.system(size: TwinFont.Size.small, weight: .semibold))
                    TextField("搜索 TA 的视频", text: $query)
                        .textFieldStyle(.plain)
                        .font(TwinFont.body)
                        .onSubmit { submitted = query.trimmingCharacters(in: .whitespaces) }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, TwinSpacing.mPlus)
                .frame(width: 220, height: 32)
                .twinGlass(in: Capsule(), interactive: true)
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.bottom, 6)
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
