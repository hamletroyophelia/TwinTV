import SwiftUI

/// 分页视频网格，对应 wiliwili `RecyclingGrid`：
/// - 列数按宽度自适应，卡片宽度保持在 230–330 之间，窗口越宽列越多（wiliwili 默认一行 4 张）；
/// - 滚动到接近末尾自动加载下一页；出错时显示错误与重试；
/// - 右下角玻璃刷新按钮与 ⌘R 刷新：保留旧内容、在按钮上转圈，成功后滚回顶部（对应上游的“刷新”动作）。
struct VideoGridView: View {
    let presenter: FeedPresenter
    let onSelect: (VideoCardItem) -> Void
    @AppStorage(AppSettings.Key.removeAds) private var removeAds = true
    @Environment(\.miniPlayerRefreshLift) private var miniPlayerRefreshLift
    @State private var toasts = TwinToastState()

    /// 显示时过滤，切换“去除广告”立即生效，不需要重新请求。
    private var visibleItems: [VideoCardItem] {
        removeAds ? presenter.items.filter { !$0.isAd } : presenter.items
    }

    private let columns = [
        GridItem(.adaptive(minimum: 230, maximum: 330), spacing: TwinSpacing.grid, alignment: .top)
    ]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id(Self.topID)
                LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.grid + 8) {
                    ForEach(visibleItems) { item in
                        Button { onSelect(item) } label: { VideoCardView(item: item).equatable() }
                            .buttonStyle(.twinCard)
                            .onAppear {
                                presenter.loadMoreIfNeeded(currentItem: item)
                                presenter.prefetchUpcomingCovers(after: item)
                            }
                            .contextMenu {
                                if let queueItem = PlayQueueItem(card: item), !item.isAd {
                                    Button("加入播放清单", systemImage: "text.badge.plus") {
                                        PlayQueueStore.shared.append(queueItem)
                                        toasts.show("已加入播放清单")
                                    }
                                    Button("下一首播放", systemImage: "text.insert") {
                                        PlayQueueStore.shared.playNext(queueItem)
                                        toasts.show("已排到下一首播放")
                                    }
                                    if case .video(let bvid) = item.target, AccountModel.shared.isLoggedIn {
                                        Button("加入稍后再看", systemImage: "clock.badge.plus") {
                                            Task {
                                                do {
                                                    try await BiliAPI.addToWatchLater(bvid: bvid)
                                                    toasts.show("已加入稍后再看")
                                                } catch {
                                                    if !error.isCancellation {
                                                        toasts.show(error.twinUserMessage, kind: .error)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    if let url = item.target.shareURL {
                                        Button("复制链接", systemImage: "link") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(url, forType: .string)
                                            toasts.show("已复制视频链接")
                                        }
                                    }
                                    Divider()
                                }
                                if let platform = presenter.recommendPlatform, item.target != .none, !item.isAd {
                                    Button("不感兴趣", systemImage: "hand.thumbsdown") {
                                        RecFeedback.shared.dislike(item, platform: platform)
                                        withAnimation(TwinMotion.standard) { presenter.remove { $0.id == item.id } }
                                    }
                                }
                                if let platform = presenter.recommendPlatform, !item.authorName.isEmpty {
                                    let isBoosted = CreatorPreferenceStore.shared.isBoosted(item.authorName, platform: platform)
                                    Button(
                                        isBoosted ? "取消优先推荐「\(item.authorName)」" : "优先推荐「\(item.authorName)」",
                                        systemImage: isBoosted ? "star.slash" : "star.fill"
                                    ) {
                                        let added = CreatorPreferenceStore.shared.toggleBoost(item.authorName, platform: platform)
                                        toasts.show(
                                            added ? "已星标「\(item.authorName)」，推荐将优先展示其作品" : "已取消优先推荐「\(item.authorName)」",
                                            kind: .success)
                                    }
                                }
                                if presenter.contentFilter, !item.authorName.isEmpty {
                                    Button("不看「\(item.authorName)」的视频", systemImage: "eye.slash") {
                                        FeedFilter.blockUp(item.authorName)
                                        presenter.remove { $0.authorName == item.authorName }
                                    }
                                }
                            }
                    }
                }
                .padding(.horizontal, TwinSpacing.page)
                .padding(.top, TwinSpacing.s)
                .padding(.bottom, TwinSpacing.l)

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
        .animation(TwinMotion.fade, value: presenter.items.isEmpty)
        .overlay(alignment: .bottomTrailing) { refreshButton }
        .twinToast(toasts)
        .task(id: ObjectIdentifier(presenter)) { presenter.loadIfNeeded() }
    }

    private static let topID = "grid-top"

    private var refreshButton: some View {
        Button { presenter.requestData(refresh: true) } label: {
            // 刷新时图标自己转，不换成另一个控件（之前换成 ProgressView 会跳一下）。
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
                retry(message)
            default:
                if presenter.reachedEnd {
                    Text("没有更多了").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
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
                TwinSkeletonGrid().transition(.opacity)
            case .error(let message):
                retry(message)
            case .loaded:
                TwinEmptyState(message: "暂无内容")
            }
        }
    }

    private func retry(_ message: String) -> some View {
        TwinEmptyState(
            systemImage: "exclamationmark.triangle", message: message, actionTitle: tr("wiliwili/home/common/refresh")
        ) { presenter.requestData(refresh: presenter.items.isEmpty) }
    }
}
