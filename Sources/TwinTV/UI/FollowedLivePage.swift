import SwiftUI

/// 我关注的直播：先是正在直播，再是暂未开播。未登录时和动态页一样提示去「我的」扫码。
struct FollowedLivePage: View {
    let onSelect: (VideoCardItem) -> Void
    @State private var account = AccountModel.shared
    @State private var model = FollowedLiveModel()
    @State private var toasts = TwinToastState()

    var body: some View {
        Group {
            if !account.isLoggedIn || model.needsLogin {
                loginGate
            } else {
                browser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: account.sessionVersion) {
            if account.isLoggedIn {
                model.prepareForAccount()
                model.loadIfNeeded()
            } else {
                model.showLoggedOut()
            }
        }
    }

    private var loginGate: some View {
        VStack(spacing: TwinSpacing.sPlus) {
            Text(tr("wiliwili/home/common/no_login")).foregroundStyle(TwinTheme.fontGrey)
            Text("在“我的”页面扫码登录后查看关注的直播").font(.callout).foregroundStyle(TwinTheme.fontGrey)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var browser: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id(Self.topID)
                if !model.liveItems.isEmpty || !model.offlineItems.isEmpty {
                    section("正在直播", count: model.liveCount)
                    if model.liveItems.isEmpty {
                        Text("关注的主播现在都没开播")
                            .font(TwinFont.body)
                            .foregroundStyle(TwinTheme.fontGrey)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, TwinSpacing.page)
                            .padding(.vertical, TwinSpacing.m)
                    } else {
                        grid(model.liveItems)
                    }
                }
                if !model.offlineItems.isEmpty {
                    section("暂未开播", count: model.offlineCount)
                    grid(model.offlineItems)
                }
                footer
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 32)
            }
            .twinScrollEdge()
            .onChange(of: model.refreshCount) {
                withAnimation(TwinMotion.standard) { proxy.scrollTo(Self.topID, anchor: .top) }
            }
        }
        .overlay { placeholder }
        .overlay(alignment: .bottomTrailing) { refreshButton }
        .twinToast(toasts)
    }

    private static let topID = "followed-live-top"
    private let columns = [
        GridItem(.adaptive(minimum: 230, maximum: 330), spacing: TwinSpacing.grid, alignment: .top)
    ]

    private func section(_ title: String, count: Int) -> some View {
        Text(count > 0 ? "\(title) · \(count)" : title)
            .font(TwinFont.sectionTitle)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TwinSpacing.page)
            .padding(.top, TwinSpacing.m)
    }

    private func grid(_ items: [VideoCardItem]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.grid + 8) {
            ForEach(items) { item in
                Button { onSelect(item) } label: { VideoCardView(item: item).equatable() }
                    .buttonStyle(.twinCard)
                    .onAppear { model.loadMoreIfNeeded(currentID: item.id) }
                    .contextMenu {
                        if let url = item.target.shareURL {
                            Button("复制链接", systemImage: "link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url, forType: .string)
                                toasts.show("已复制直播间链接")
                            }
                        }
                    }
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.s)
        .padding(.bottom, TwinSpacing.s)
    }

    private var refreshButton: some View {
        Button { model.refresh() } label: {
            Image(systemName: "arrow.clockwise").font(TwinFont.sectionTitle)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.isRefreshing)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.twinPress)
        .twinGlass(in: Circle(), interactive: true)
        .keyboardShortcut("r", modifiers: .command)
        .twinIconLabel(tr("wiliwili/home/common/refresh") + "（⌘R）")
        .padding(TwinSpacing.page)
        .disabled(model.isRefreshing)
    }

    @ViewBuilder
    private var footer: some View {
        if model.hasItems {
            switch model.state {
            case .error(let message):
                retry(message)
            default:
                if model.reachedEnd {
                    Text("没有更多了").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if !model.hasItems {
            switch model.state {
            case .idle, .loading:
                TwinSkeletonGrid().transition(.opacity)
            case .error(let message):
                retry(message)
            case .loaded:
                TwinEmptyState(message: "还没有关注的主播")
            }
        }
    }

    private func retry(_ message: String) -> some View {
        TwinEmptyState(systemImage: "exclamationmark.triangle", message: message, actionTitle: tr("wiliwili/home/common/refresh")) {
            model.refresh()
        }
    }
}

/// 关注直播的分页。正在直播翻完（短页）后自动接未开播，不用再滚一次才出现下半页。
@MainActor
@Observable
final class FollowedLiveModel {
    private(set) var lists = FollowedLiveLists()
    private(set) var state: FeedPresenter.State = .idle
    private(set) var isRefreshing = false
    private(set) var refreshCount = 0
    private(set) var needsLogin = false

    private var requesting = false
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?

    var liveItems: [VideoCardItem] { lists.live.map { VideoCardItem(followed: $0) } }
    var offlineItems: [VideoCardItem] { lists.offline.map { VideoCardItem(followed: $0) } }
    var liveCount: Int { lists.liveTotal > 0 ? lists.liveTotal : lists.live.count }
    var offlineCount: Int { lists.offlineTotal > 0 ? lists.offlineTotal : lists.offline.count }
    var hasItems: Bool { !lists.live.isEmpty || !lists.offline.isEmpty }
    var reachedEnd: Bool { lists.phase == .done }

    /// 登录态从“未登录”变回来时清掉空态，重新拉第一页。已经在看的列表不动。
    func prepareForAccount() {
        guard needsLogin || state == .idle else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        requesting = false
        isRefreshing = false
        needsLogin = false
        lists.reset()
        state = .idle
    }

    func showLoggedOut() {
        generation &+= 1
        task?.cancel()
        task = nil
        requesting = false
        isRefreshing = false
        needsLogin = true
        lists.reset()
        state = .loaded
    }

    func loadIfNeeded() {
        guard state == .idle, !needsLogin else { return }
        requestNext()
    }

    func refresh() {
        guard !needsLogin else { return }
        generation &+= 1
        task?.cancel()
        task = nil
        requesting = false
        lists.phase = .live(page: 1)
        requestNext()
    }

    func loadMoreIfNeeded(currentID: String) {
        let tail = (lists.live + lists.offline).suffix(20).map { "follow-\($0.roomID)" }
        guard tail.contains(currentID) else { return }
        requestNext()
    }

    private func requestNext() {
        guard !requesting, lists.phase != .done, !needsLogin else { return }
        let phase = lists.phase
        requesting = true
        let token = generation
        let spinning = hasItems && phase == .live(page: 1)
        if spinning {
            isRefreshing = true
        } else if !hasItems {
            state = .loading
        }
        task = Task {
            do {
                let page: LiveFollowPage
                switch phase {
                case .live(let n):
                    page = try await BiliAPI.getFollowedLive(page: n)
                case .offline(let n):
                    page = try await BiliAPI.getFollowedOffline(page: n)
                case .done:
                    return
                }
                guard token == generation, !Task.isCancelled else { return }
                let short = page.rooms.count < FollowedLiveLists.pageSize
                lists.take(page)
                if spinning { refreshCount += 1 }
                state = .loaded
                requesting = false
                isRefreshing = false
                // 这一侧已经到底：马上拉另一侧，短列表不用滚到尽头才看得到没开播的。
                if short, lists.phase != .done { requestNext() }
            } catch let error as BiliError where error.code == -101 {
                guard token == generation else { return }
                needsLogin = true
                state = .loaded
                requesting = false
                isRefreshing = false
            } catch {
                guard token == generation, !error.isCancellation else { return }
                state = .error(error.twinUserMessage)
                requesting = false
                isRefreshing = false
            }
        }
    }
}
