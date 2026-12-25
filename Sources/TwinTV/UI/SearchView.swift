import SwiftUI

/// 跨平台搜索页：支持哔哩哔哩（视频 / UP 主 / 番剧 / 影视）与 YouTube，同时支持直接粘贴视频链接或 BV 号跳转播放。
struct SearchView: View {
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void
    @Environment(\.openUpSpace) private var openUpSpace
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true

    enum Kind: String, CaseIterable, Hashable {
        case video, user = "bili_user", bangumi = "media_bangumi", cinema = "media_ft", youtube

        var title: String {
            switch self {
            case .video: "视频"
            case .user: "UP 主"
            case .bangumi: tr("wiliwili/home/bangumi/tab")
            case .cinema: tr("wiliwili/home/cinema/tab")
            case .youtube: "YouTube"
            }
        }
    }

    static func availableKinds(bilibiliOn: Bool, youtubeOn: Bool) -> [Kind] {
        var list: [Kind] = []
        if bilibiliOn { list.append(contentsOf: [.video, .user, .bangumi, .cinema]) }
        if youtubeOn { list.append(.youtube) }
        return list.isEmpty ? [.video] : list
    }

    @State private var text = ""
    @State private var keyword = ""
    @State private var kind: Kind = .video
    @State private var order: BiliAPI.SearchOrder = .totalrank
    @State private var duration: BiliAPI.SearchDuration = .all
    @State private var userOrder: BiliAPI.SearchUserOrder = .defaultOrder
    @State private var ytFilter: YouTubeAPI.SearchFilter = .relevance
    @State private var results: FeedPresenter?
    @State private var userResults: UserSearchPresenter?
    @State private var hots: [SearchHot] = []
    @AppStorage("searchHistory") private var historyData = Data()
    @FocusState private var focused: Bool

    private var visibleKinds: [Kind] { Self.availableKinds(bilibiliOn: bilibiliOn, youtubeOn: youtubeOn) }
    private var directMatch: LinkRouter.Match? { LinkRouter.parse(text) }

    private var history: [String] {
        (try? JSONDecoder().decode([String].self, from: historyData)) ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.m) {
                Button(action: onClose) { Image(systemName: "chevron.left").font(TwinFont.sectionTitle) }
                    .buttonStyle(.twinPress)
                    .help("返回（Esc）")
                TextField("搜索 B 站 / YouTube，或粘贴视频链接 / BV 号", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: TwinFont.Size.large))
                    .padding(.horizontal, TwinSpacing.m)
                    .frame(height: 34)
                    .background(TwinTheme.searchBackground, in: RoundedRectangle(cornerRadius: TwinRadius.small))
                    .focused($focused)
                    .onSubmit { submit(text) }
                if let match = directMatch {
                    let accent: Color = {
                        if case .youtube = match.target { return TwinTheme.youtube }
                        return TwinTheme.bilibili
                    }()
                    Button {
                        onClose()
                        onSelect(match.cardItem)
                    } label: {
                        Label("直接打开", systemImage: "play.fill")
                            .font(TwinFont.subTab)
                            .foregroundStyle(TwinTheme.text(for: accent))
                            .padding(.horizontal, TwinSpacing.m)
                            .frame(height: 32)
                            .twinCapsule(.tinted(accent))
                            .overlay(Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 0.75))
                    }
                    .buttonStyle(.twinPress)
                    .help(match.label)
                }
            }
            .padding(.horizontal, TwinSpacing.xl)
            .padding(.top, 36)
            .padding(.bottom, TwinSpacing.s)

            if keyword.isEmpty {
                suggestions
            } else {
                HStack {
                    TwinTabBar(tabs: visibleKinds, selection: $kind, title: \.title)
                    Spacer()
                    if kind == .video {
                        TwinFilterMenu(
                            systemImage: "arrow.up.arrow.down", options: BiliAPI.SearchOrder.allCases,
                            selection: $order, title: \.title)
                        TwinFilterMenu(
                            systemImage: "clock", options: BiliAPI.SearchDuration.allCases,
                            selection: $duration, title: \.title)
                    } else if kind == .user {
                        TwinFilterMenu(
                            systemImage: "arrow.up.arrow.down", options: BiliAPI.SearchUserOrder.allCases,
                            selection: $userOrder, title: \.title)
                    } else if kind == .youtube {
                        TwinFilterMenu(
                            systemImage: "arrow.up.arrow.down", options: YouTubeAPI.SearchFilter.allCases,
                            selection: $ytFilter, title: \.title)
                    }
                }
                .padding(.horizontal, TwinSpacing.l)
                if kind == .user, let userResults {
                    UserSearchGridView(
                        presenter: userResults,
                        onOpenUser: { openUpSpace($0.mid) },
                        onOpenLive: { user in
                            onSelect(
                                VideoCardItem(
                                    id: "live-\(user.roomID)", cover: BiliImage.url(user.upic, BiliImage.faceExt),
                                    title: "\(user.plainName) 的直播间", author: user.plainName, viewCount: "",
                                    danmakuCount: "", rightBottomBadge: "直播中", reason: "", promotionMark: nil,
                                    target: .live(roomID: user.roomID)))
                        }
                    )
                    .id(ObjectIdentifier(userResults))
                } else if let results {
                    VideoGridView(presenter: results, onSelect: onSelect).id(ObjectIdentifier(results))
                }
            }
        }
        .background(TwinTheme.background)
        .onAppear {
            focused = true
            if !visibleKinds.contains(kind), let first = visibleKinds.first { kind = first }
        }
        .task { if bilibiliOn { hots = (try? await BiliAPI.getSearchHots()) ?? [] } }
        .onChange(of: kind) { reload() }
        .onChange(of: order) { reload() }
        .onChange(of: duration) { reload() }
        .onChange(of: userOrder) { reload() }
        .onChange(of: ytFilter) { reload() }
    }

    private var suggestions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !history.isEmpty {
                    HStack {
                        Text("搜索历史").font(TwinFont.sectionTitle)
                        Spacer()
                        Button("清空") { historyData = Data() }.buttonStyle(.twinPress).foregroundStyle(TwinTheme.fontGrey)
                    }
                    FlowTags(tags: history) { submit($0) }
                }
                Text("热搜").font(TwinFont.sectionTitle)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: TwinSpacing.m) {
                    ForEach(Array(hots.enumerated()), id: \.offset) { i, hot in
                        Button {
                            submit(hot.keyword)
                        } label: {
                            HStack(spacing: TwinSpacing.s) {
                                Text("\(i + 1)").monospacedDigit()
                                    .foregroundStyle(i < 3 ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                                    .frame(width: 22, alignment: .leading)
                                Text(hot.showName.isEmpty ? hot.keyword : hot.showName).lineLimit(1)
                                if !hot.icon.isEmpty {
                                    RemoteImage(url: URL(string: hot.icon), contentMode: .fit, width: 48)
                                        .frame(height: 14)
                                }
                            }
                            .font(TwinFont.body)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.twinPress)
                    }
                }
            }
            .padding(TwinSpacing.xl)
        }
    }

    private func submit(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if let match = LinkRouter.parse(q) {
            onClose()
            onSelect(match.cardItem)
            return
        }
        text = q
        keyword = q
        var list = history.filter { $0 != q }
        list.insert(q, at: 0)
        historyData = (try? JSONEncoder().encode(Array(list.prefix(20)))) ?? Data()
        reload()
    }

    private func reload() {
        guard !keyword.isEmpty else { return }
        userResults?.cancel()
        if kind == .user {
            userResults = UserSearchPresenter(keyword: keyword, order: userOrder)
        } else if kind == .youtube {
            results = .youtubeSearch(keyword, filter: ytFilter)
        } else {
            results = .search(keyword: keyword, type: kind.rawValue, order: kind == .video ? order : .totalrank,
                duration: kind == .video ? duration : .all)
        }
    }
}

/// UP 主搜索分页状态。
@MainActor
@Observable
final class UserSearchPresenter {
    let keyword: String
    let order: BiliAPI.SearchUserOrder

    private(set) var items: [SearchUser] = []
    private(set) var loading = false
    private(set) var reachedEnd = false
    private(set) var error: String?
    private var nextPage = 1
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(keyword: String, order: BiliAPI.SearchUserOrder) {
        self.keyword = keyword
        self.order = order
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
        loading = false
    }

    func loadIfNeeded() {
        guard items.isEmpty, !loading, !reachedEnd else { return }
        loadMore()
    }

    func loadMoreIfNeeded(current: SearchUser) {
        guard !loading, !reachedEnd, let last = items.suffix(6).first, current.id == last.id || current.id == items.last?.id else { return }
        loadMore()
    }

    func loadMore() {
        guard !loading, !reachedEnd else { return }
        loading = true
        error = nil
        let page = nextPage
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            defer { self?.loading = false }
            do {
                guard let self else { return }
                let res = try await BiliAPI.searchUsers(keyword: self.keyword, page: page, order: self.order)
                guard !Task.isCancelled else { return }
                let existing = Set(self.items.map(\.mid))
                self.items.append(contentsOf: res.result.filter { $0.mid != 0 && !existing.contains($0.mid) })
                self.nextPage = page + 1
                self.reachedEnd = res.page >= res.numPages || res.result.isEmpty
            } catch {
                guard !error.isCancellation, let self else { return }
                self.error = error.twinUserMessage
            }
        }
    }
}

/// UP 主搜索结果网格：头像、昵称、等级/直播状态、粉丝与投稿数、简介；点击进入 UP 主空间。
private struct UserSearchGridView: View {
    let presenter: UserSearchPresenter
    let onOpenUser: (SearchUser) -> Void
    let onOpenLive: (SearchUser) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 290, maximum: 420), spacing: TwinSpacing.m, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.m) {
                ForEach(presenter.items) { user in
                    userCard(user)
                        .onAppear { presenter.loadMoreIfNeeded(current: user) }
                }
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.top, TwinSpacing.s)
            .padding(.bottom, TwinSpacing.xl)

            if !presenter.items.isEmpty {
                Group {
                    if let err = presenter.error {
                        HStack(spacing: TwinSpacing.s) {
                            Text(err).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                            Button("重试") { presenter.loadMore() }.buttonStyle(.twinPress)
                        }
                    } else if presenter.reachedEnd {
                        Text("没有更多了").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, TwinSpacing.xl)
            }
        }
        .twinScrollEdge()
        .overlay {
            if presenter.items.isEmpty {
                if presenter.loading {
                    TwinSkeletonList().padding(TwinSpacing.xl)
                } else if let err = presenter.error {
                    VStack(spacing: TwinSpacing.s) {
                        Text(err).foregroundStyle(TwinTheme.fontGrey)
                        Button("重试") { presenter.loadMore() }.buttonStyle(.twinPress)
                    }
                } else if presenter.reachedEnd {
                    TwinEmptyState(systemImage: "person.slash", message: "没有找到相关 UP 主")
                }
            }
        }
        .task(id: ObjectIdentifier(presenter)) { presenter.loadIfNeeded() }
    }

    private func userCard(_ user: SearchUser) -> some View {
        Button { onOpenUser(user) } label: {
            HStack(spacing: TwinSpacing.m) {
                RemoteImage(url: BiliImage.url(user.upic, BiliImage.faceExt), width: 112)
                    .frame(width: 52, height: 52)
                    .background(TwinTheme.fillStrong)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(TwinTheme.hairline, lineWidth: 0.5))

                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    HStack(spacing: TwinSpacing.xs) {
                        Text(user.plainName)
                            .font(TwinFont.cardTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if user.level > 0 {
                            Text("LV\(user.level)")
                                .font(.system(size: TwinFont.Size.nano, weight: .bold))
                                .foregroundStyle(TwinTheme.fontGrey)
                                .padding(.horizontal, TwinSpacing.xs)
                                .frame(height: 16)
                                .twinCapsule(.neutral)
                        }
                        if user.isLive, user.roomID > 0 {
                            Button { onOpenLive(user) } label: {
                                Text("直播中")
                                    .font(.system(size: TwinFont.Size.nano, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, TwinSpacing.xs)
                                    .frame(height: 16)
                                    .twinCapsule(.filled(TwinTheme.bilibili))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("粉丝 \(TwinFormat.num2w(user.fans)) · 投稿 \(user.videos)")
                        .font(TwinFont.meta)
                        .foregroundStyle(TwinTheme.fontGrey)
                        .lineLimit(1)
                    let bio = user.verifyDesc.isEmpty ? user.usign : user.verifyDesc
                    if !bio.isEmpty {
                        Text(bio)
                            .font(TwinFont.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(TwinSpacing.m)
            .twinSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.twinPress)
    }
}

/// 自动换行的标签列表（搜索历史）。
struct FlowTags: View {
    let tags: [String]
    let onTap: (String) -> Void

    var body: some View {
        FlowLayout(spacing: TwinSpacing.s) {
            ForEach(tags, id: \.self) { tag in
                Button { onTap(tag) } label: {
                    Text(tag).font(TwinFont.small)
                        .padding(.horizontal, TwinSpacing.sPlus).padding(.vertical, 5)
                        .twinCapsule(.neutral)
                }
                .buttonStyle(.twinPress)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
