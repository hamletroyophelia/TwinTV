import SwiftUI

/// 动态，照 wiliwili `dynamic_tab.xml`：顶部横排“全部”与最近有更新的关注 UP 主（头像，有更新带粉点），
/// 下方是视频动态网格；点某个 UP 主只看他的投稿。需要登录。
struct DynamicTabView: View {
    enum FeedKind: CaseIterable, Hashable {
        case video, posts
        var title: String { self == .video ? "视频动态" : "图文帖子" }
    }

    let onSelect: (VideoCardItem) -> Void
    @State private var account = AccountModel.shared
    @State private var showLogin = false
    @State private var ups: [DynamicUp] = []
    @State private var selected: UInt64?
    @State private var kind: FeedKind = .video
    @State private var feed = FeedPresenter.dynamicAll()
    @State private var postFeed = CommunityPostPresenter.bilibili()
    @State private var lastSessionVersion: Int?
    @Environment(\.openUpSpace) private var openUpSpace

    var body: some View {
        VStack(spacing: 0) {
            if account.isLoggedIn {
                upRow
                    .padding(.top, 34)
                HStack(spacing: TwinSpacing.m) {
                    TwinTabBar(tabs: FeedKind.allCases, selection: $kind, title: \.title, compact: true)
                    if let up = ups.first(where: { $0.mid == selected }) {
                        Text(kind == .video ? "只看 \(up.uname) 的投稿" : "只看 \(up.uname) 的图文")
                            .font(TwinFont.sectionTitle)
                            .lineLimit(1)
                        Spacer()
                        Button { openUpSpace(up.mid) } label: {
                            Label("进入 TA 的空间", systemImage: "person.crop.circle")
                                .font(TwinFont.label)
                                .padding(.horizontal, TwinSpacing.m)
                                .frame(height: 28)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.twinPress)
                        .twinGlass(in: Capsule(), interactive: true)
                    } else {
                        Spacer()
                    }
                }
                .padding(.horizontal, TwinSpacing.page)
                .padding(.bottom, TwinSpacing.s)
                Divider()
                if kind == .video {
                    VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
                } else {
                    CommunityPostFeedView(
                        presenter: postFeed,
                        onSelectVideo: onSelect,
                        emptyMessage: "暂无图文动态，试试切换其他 UP 主或稍后刷新"
                    )
                    .id(ObjectIdentifier(postFeed))
                }
            } else {
                VStack(spacing: TwinSpacing.l) {
                    Image(systemName: "rectangle.stack.badge.play.fill")
                        .font(.system(size: 39)).foregroundStyle(TwinTheme.bilibili)
                        .frame(width: 88, height: 88)
                        .twinTintedGlass(in: Circle(), accent: TwinTheme.bilibili)
                        .accessibilityHidden(true)
                    VStack(spacing: TwinSpacing.s) {
                        Text("关注动态").font(TwinFont.pageTitle)
                        Text("登录哔哩哔哩，查看关注的 UP 主发布的视频和图文。")
                            .font(TwinFont.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if account.isRestoring {
                        ProgressView("正在恢复登录…")
                    } else {
                        Button { showLogin = true } label: {
                            Label("扫码登录", systemImage: "qrcode.viewfinder")
                                .font(TwinFont.tab).padding(.horizontal, TwinSpacing.xl).padding(.vertical, TwinSpacing.sPlus)
                                .twinCapsule(.filled(TwinTheme.bilibili)).foregroundStyle(.white)
                        }
                        .buttonStyle(.twinPress)
                        if let notice = account.message {
                            Text(notice).font(TwinFont.small).foregroundStyle(.secondary)
                            Button("重试", action: account.retry)
                        }
                    }
                }
                .padding(TwinSpacing.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $showLogin) { QRLoginView() }
            }
        }
        .task(id: account.sessionVersion) {
            if let last = lastSessionVersion, last != account.sessionVersion {
                feed.cancel()
                feed = .dynamicAll()
                postFeed = .bilibili()
                selected = nil
            }
            lastSessionVersion = account.sessionVersion
            guard account.isLoggedIn else {
                ups = []
                return
            }
            ups = (try? await BiliAPI.getDynamicUpList()) ?? []
        }
    }

    private var upRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: TwinSpacing.l) {
                upButton(name: "全部", face: nil, hasUpdate: false, isSelected: selected == nil) {
                    selected = nil
                    feed.cancel()
                    feed = .dynamicAll()
                    postFeed = .bilibili()
                }
                ForEach(ups) { up in
                    upButton(name: up.uname, face: up.face, hasUpdate: up.hasUpdate, isSelected: selected == up.mid) {
                        selected = up.mid
                        feed.cancel()
                        feed = .userVideos(mid: up.mid)
                        postFeed = .bilibili(hostMid: up.mid)
                    }
                    .contextMenu { Button("进入 TA 的空间") { openUpSpace(up.mid) } }
                }
            }
            .padding(.horizontal, TwinSpacing.xl)
            .padding(.vertical, TwinSpacing.sPlus)
        }
    }

    private func upButton(
        name: String, face: String?, hasUpdate: Bool, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: TwinSpacing.xs) {
                Group {
                    if let face {
                        RemoteImage(url: BiliImage.url(face, BiliImage.faceExt), width: 64)
                .background(TwinTheme.placeholder)
                    } else {
                        Image(systemName: "square.grid.2x2.fill").resizable().scaledToFit().padding(TwinSpacing.m)
                            .foregroundStyle(TwinTheme.bilibiliText)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay(Circle().stroke(isSelected ? TwinTheme.bilibili : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if hasUpdate { Circle().fill(TwinTheme.bilibili).frame(width: 8, height: 8) }
                }
                Text(name).font(TwinFont.caption).lineLimit(1).frame(width: 56 * TwinTextScale.current)
                    .foregroundStyle(isSelected ? TwinTheme.bilibiliText : .primary)
            }
        }
        .buttonStyle(.twinPress)
    }
}
