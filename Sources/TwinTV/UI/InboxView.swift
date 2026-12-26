import SwiftUI

// 消息：回复我的、@我的、收到的赞。移植自 wiliwili `msg_feed_reply/at/like`（`source/api/mine_api.cpp`）
// 与 `InboxFeed`，延用仅提供互动通知的产品范围。

/// 一条消息（三种消息共用）：谁、做了什么、对哪条内容。
struct InboxFeedItem: Identifiable, Hashable, Sendable {
    let id: UInt64
    let users: [String]
    let avatar: String
    let action: String
    let content: String
    let target: String
    let uri: String
    let time: Int

    var destination: URL? {
        var value = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("//") { value = "https:" + value }
        guard var parts = URLComponents(string: value), let host = parts.host?.lowercased(),
              host == "bilibili.com" || host.hasSuffix(".bilibili.com"),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else { return nil }
        parts.scheme = "https"
        return parts.url
    }
}

/// 对应 `MsgFeedCursor`：按 (id, time) 游标翻页。
struct InboxPage: Decodable, Sendable {
    var items: [InboxFeedItem] = []
    var isEnd = true
    var cursorID: UInt64 = 0
    var cursorTime = 0

    struct User: Decodable { var nickname = ""; var avatar = ""
        enum CodingKeys: String, CodingKey { case nickname, avatar }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nickname = c.string(.nickname); avatar = c.string(.avatar)
        }
    }
    struct Detail: Decodable { var title = ""; var sourceContent = ""; var uri = ""; var business = ""
        enum CodingKeys: String, CodingKey { case title, source_content, uri, business }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.string(.title); sourceContent = c.string(.source_content); uri = c.string(.uri)
            business = c.string(.business)
        }
    }
    struct Raw: Decodable {
        var id: UInt64 = 0; var user: User?; var users: [User] = []; var item: Detail?; var time = 0; var counts = 0
        enum CodingKeys: String, CodingKey { case id, user, users, item, reply_time, at_time, like_time, counts }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.uint64(.id)
            user = try? c.decodeIfPresent(User.self, forKey: .user)
            users = c.list(.users)
            item = try? c.decodeIfPresent(Detail.self, forKey: .item)
            time = max(c.int(.reply_time), c.int(.at_time), c.int(.like_time))
            counts = c.int(.counts)
        }
    }

    enum CodingKeys: String, CodingKey { case items, cursor, total }
    enum CursorKeys: String, CodingKey { case is_end, id, time }

    init(from decoder: Decoder) throws {
        var c = try decoder.container(keyedBy: CodingKeys.self)
        // “收到的赞”的数据包在 total 里。
        if let total = try? c.nestedContainer(keyedBy: CodingKeys.self, forKey: .total) { c = total }
        let raws: [Raw] = c.list(.items)
        if let cur = try? c.nestedContainer(keyedBy: CursorKeys.self, forKey: .cursor) {
            isEnd = cur.bool(.is_end)
            cursorID = cur.uint64(.id)
            cursorTime = cur.int(.time)
        }
        items = raws.filter { $0.id > 0 }.map { r in
            let names = r.user.map { [$0.nickname] } ?? r.users.map(\.nickname)
            let avatar = r.user?.avatar ?? r.users.first?.avatar ?? ""
            let detail = r.item
            return InboxFeedItem(
                id: r.id, users: names.filter { !$0.isEmpty }, avatar: avatar,
                action: r.counts > 1 ? "等\(r.counts)人" : "",
                content: detail?.sourceContent ?? "", target: detail?.title ?? "", uri: detail?.uri ?? "",
                time: r.time)
        }
    }
}

extension BiliAPI {
    enum InboxKind: String, CaseIterable, Sendable {
        case reply, at, like

        var url: String { apiBase + "/x/msgfeed/\(rawValue)" }
        var timeKey: String { "\(rawValue)_time" }
        var title: String {
            switch self {
            case .reply: tr("wiliwili/inbox/tab/reply")
            case .at: tr("wiliwili/inbox/tab/at")
            case .like: tr("wiliwili/inbox/tab/like")
            }
        }
    }

    static func getInbox(_ kind: InboxKind, id: UInt64, time: Int) async throws -> InboxPage {
        try await BiliHTTP.shared.getResult(kind.url, [("id", String(id)), (kind.timeKey, String(time))])
    }
}

@MainActor @Observable
final class InboxModel {
    typealias Load = @Sendable (BiliAPI.InboxKind, UInt64, Int) async throws -> InboxPage
    let kind: BiliAPI.InboxKind
    private let fetch: Load
    private(set) var items: [InboxFeedItem] = []
    private(set) var isEnd = false
    private(set) var loading = false
    private(set) var error: String?
    private var cursor: (UInt64, Int) = (0, 0)
    private var seen = Set<UInt64>()
    private var cursors = Set<String>()
    private var generation = 0
    private var retryRefresh = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(kind: BiliAPI.InboxKind, fetch: @escaping Load = BiliAPI.getInbox) {
        self.kind = kind
        self.fetch = fetch
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        loading = false
    }

    func retry() { loadMore(refresh: retryRefresh) }
    func waitForLoad() async { await task?.value }

    func loadMore(refresh: Bool = false) {
        if refresh { cancel() }
        guard !loading, refresh || !isEnd else { return }
        loading = true
        error = nil
        retryRefresh = refresh
        let token = generation
        let position = refresh ? (UInt64(0), 0) : cursor
        task = Task { [weak self, fetch, kind] in
            defer {
                if let self, generation == token {
                    loading = false
                    task = nil
                }
            }
            do {
                let page = try await fetch(kind, position.0, position.1)
                guard let self, !Task.isCancelled, generation == token else { return }
                if refresh { items = []; seen = []; cursors = [] }
                items += page.items.filter { seen.insert($0.id).inserted }
                let next = "\(page.cursorID):\(page.cursorTime)"
                isEnd = page.isEnd || page.items.isEmpty || (page.cursorID == 0 && page.cursorTime == 0)
                    || !cursors.insert(next).inserted
                cursor = (page.cursorID, page.cursorTime)
            } catch {
                guard let self, generation == token, !error.isCancellation else { return }
                self.error = error.twinUserMessage
            }
        }
    }
}

struct InboxView: View {
    let onOpen: (VideoCardItem) -> Void
    let onClose: () -> Void
    @State private var kind: BiliAPI.InboxKind = .reply
    @State private var models = BiliAPI.InboxKind.allCases.map { InboxModel(kind: $0) }
    private var selected: InboxModel { models.first { $0.kind == kind } ?? models[0] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.m) {
                Text("互动消息").font(TwinFont.sectionTitle)
                Spacer()
                TwinIconButton(systemImage: "arrow.clockwise", help: "刷新消息") { selected.loadMore(refresh: true) }
                    .disabled(selected.loading)
                Button("完成", action: onClose).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, TwinSpacing.xl).padding(.top, TwinSpacing.l)
            TwinTabBar(tabs: BiliAPI.InboxKind.allCases, selection: $kind, title: \.title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, TwinSpacing.l).padding(.vertical, TwinSpacing.s)
            Divider()
            if AccountModel.shared.isLoggedIn {
                list(selected).id(kind)
            } else {
                TwinEmptyState(systemImage: "person.crop.circle", message: "登录哔哩哔哩后即可查看消息")
            }
        }
        .frame(width: 680, height: 472)
        .background(TwinTheme.background)
        .onDisappear { models.forEach { $0.cancel() } }
        .onChange(of: AccountModel.shared.scope) { onClose() }
    }

    private func list(_ m: InboxModel) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(m.items) { item in
                    Group {
                        if let url = item.destination, let target = LinkRouter.parse(url) {
                            Button { onOpen(target.cardItem) } label: { row(item) }
                                .buttonStyle(.twinPress)
                        } else if let url = item.destination {
                            Link(destination: url) {
                                HStack(spacing: 0) {
                                    row(item)
                                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary).padding(.trailing, TwinSpacing.l)
                                }
                            }.buttonStyle(.plain).help("在哔哩哔哩网站上查看")
                        } else { row(item) }
                    }
                    Divider().padding(.leading, 68)
                }
                Group {
                    if let error = m.error {
                        Text(error)
                        Button("重试") { m.retry() }
                    } else if m.loading { ProgressView().controlSize(.small) }
                    else if m.isEnd {
                        if m.items.isEmpty {
                            TwinEmptyState(systemImage: "bell", message: "暂无\(m.kind.title)消息")
                                .padding(.top, TwinSpacing.xl)
                        } else { Text("已显示全部消息") }
                    } else { Button("加载更多") { m.loadMore() } }
                }
                .font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey)
                .frame(maxWidth: .infinity).padding(TwinSpacing.l)
            }
        }
        .onAppear { if m.items.isEmpty, m.error == nil { m.loadMore() } }
    }

    private func row(_ item: InboxFeedItem) -> some View {
        HStack(alignment: .top, spacing: TwinSpacing.m) {
            RemoteImage(url: BiliImage.url(item.avatar, BiliImage.faceExt), width: 64)
                .background(TwinTheme.placeholder)
                .frame(width: 40, height: 40).clipShape(Circle())
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack(spacing: TwinSpacing.xs) {
                    Text(item.users.isEmpty ? "哔哩哔哩用户" : item.users.prefix(3).joined(separator: "、")).font(TwinFont.subTab).lineLimit(1)
                    if !item.action.isEmpty { Text(item.action).foregroundStyle(TwinTheme.fontGrey) }
                    Spacer()
                    if item.time > 0 { Text(TwinFormat.sec2date(item.time)).font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey) }
                }
                if !item.content.isEmpty { Text(item.content).font(TwinFont.body).lineLimit(3) }
                if !item.target.isEmpty {
                    Text(item.target).font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
                }
            }
        }
        .padding(.horizontal, TwinSpacing.xl).padding(.vertical, TwinSpacing.m)
        .contentShape(Rectangle())
    }
}
