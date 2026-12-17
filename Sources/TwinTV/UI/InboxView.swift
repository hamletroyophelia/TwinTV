import SwiftUI

// 消息：回复我的、@我的、收到的赞。移植自 wiliwili `msg_feed_reply/at/like`（`source/api/mine_api.cpp`）
// 与 `InboxFeed`。私信（聊天）未做。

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
        items = raws.map { r in
            let names = r.user.map { [$0.nickname] } ?? r.users.map(\.nickname)
            let avatar = r.user?.avatar ?? r.users.first?.avatar ?? ""
            let detail = r.item
            return InboxFeedItem(
                id: r.id, users: names, avatar: avatar,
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

@MainActor
@Observable
final class InboxModel {
    let kind: BiliAPI.InboxKind
    private(set) var items: [InboxFeedItem] = []
    private(set) var isEnd = false
    private(set) var loading = false
    private(set) var error: String?
    private var cursor: (UInt64, Int) = (0, 0)

    init(kind: BiliAPI.InboxKind) { self.kind = kind }

    func loadMore() {
        guard !loading, !isEnd else { return }
        loading = true
        Task {
            do {
                let page = try await BiliAPI.getInbox(kind, id: cursor.0, time: cursor.1)
                items += page.items
                isEnd = page.isEnd || page.items.isEmpty
                cursor = (page.cursorID, page.cursorTime)
            } catch {
                self.error = (error as? BiliError)?.message ?? error.localizedDescription
            }
            loading = false
        }
    }
}

/// 消息页，照 wiliwili `inbox_view.xml`：顶部“回复我的 / @我的 / 收到的赞”，下方消息列表。
struct InboxView: View {
    let onOpenVideo: (String) -> Void
    let onClose: () -> Void
    @State private var kind: BiliAPI.InboxKind = .reply
    @State private var models: [BiliAPI.InboxKind: InboxModel] = [:]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onClose) { Image(systemName: "chevron.left").font(TwinFont.sectionTitle) }
                    .buttonStyle(.twinPress)
                TwinTabBar(tabs: BiliAPI.InboxKind.allCases, selection: $kind, title: \.title)
                Spacer()
            }
            .padding(.horizontal, TwinSpacing.xl).padding(.top, 36).padding(.bottom, TwinSpacing.s)
            Divider()
            if AccountModel.shared.isLoggedIn {
                list(model(for: kind)).id(kind)
            } else {
                Text("请先在“我的”页面扫码登录").foregroundStyle(TwinTheme.fontGrey)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(TwinTheme.background)
        .onExitCommand { onClose() }
    }

    private func model(for kind: BiliAPI.InboxKind) -> InboxModel {
        if let m = models[kind] { return m }
        let m = InboxModel(kind: kind)
        DispatchQueue.main.async { models[kind] = m }
        return m
    }

    private func list(_ m: InboxModel) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(m.items) { item in
                    Button { open(item) } label: { row(item) }.buttonStyle(.twinPress)
                        .onAppear { if item.id == m.items.last?.id { m.loadMore() } }
                    Divider().padding(.leading, 68)
                }
                Group {
                    if let error = m.error { Text(error) }
                    else if m.loading { ProgressView().controlSize(.small) }
                    else if m.isEnd { Text(m.items.isEmpty ? "暂无消息" : "没有更多了") }
                }
                .font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey)
                .frame(maxWidth: .infinity).padding(TwinSpacing.l)
            }
        }
        .onAppear { if m.items.isEmpty { m.loadMore() } }
    }

    private func row(_ item: InboxFeedItem) -> some View {
        HStack(alignment: .top, spacing: TwinSpacing.m) {
            RemoteImage(url: BiliImage.url(item.avatar, BiliImage.faceExt), width: 64)
                .background(TwinTheme.placeholder)
            .frame(width: 40, height: 40).clipShape(Circle())
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack(spacing: TwinSpacing.xs) {
                    Text(item.users.prefix(3).joined(separator: "、")).font(TwinFont.subTab)
                    if !item.action.isEmpty { Text(item.action).foregroundStyle(TwinTheme.fontGrey) }
                    Spacer()
                    Text(TwinFormat.sec2date(item.time)).font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey)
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

    /// 消息指向视频时在应用内打开，否则交给浏览器（与上游一致）。
    private func open(_ item: InboxFeedItem) {
        if let range = item.uri.range(of: #"BV[0-9A-Za-z]{10}"#, options: .regularExpression) {
            onOpenVideo(String(item.uri[range]))
        } else if let url = URL(string: item.uri), url.scheme?.hasPrefix("http") == true {
            NSWorkspace.shared.open(url)
        }
    }
}
