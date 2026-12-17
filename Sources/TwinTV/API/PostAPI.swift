import Foundation

// 发内容的接口：评论 / 回复、弹幕，以及楼中楼的完整列表。对应 wiliwili `BilibiliClient` 的
// add_comment、get_comment_detail（`/x/v2/reply/reply`）与 send_danmaku（`/x/v2/dm/post`）。
// 发送类接口都需要登录（csrf），内容会真实发到当前登录的账号上；这里只在用户手动点“发送”时调用。

/// 楼中楼的一页。
struct SubReplyPage: Decodable, Sendable {
    var replies: [Comment] = []
    var count = 0
    var page = 1
    var size = 20
    var upperMid: UInt64 = 0

    enum CodingKeys: String, CodingKey { case replies, page, upper }
    enum PageKeys: String, CodingKey { case count, num, size }
    enum UpperKeys: String, CodingKey { case mid }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        replies = c.list(.replies)
        if let p = try? c.nestedContainer(keyedBy: PageKeys.self, forKey: .page) {
            count = p.int(.count)
            page = p.int(.num, default: 1)
            size = p.int(.size, default: 20)
        }
        if let up = try? c.nestedContainer(keyedBy: UpperKeys.self, forKey: .upper) { upperMid = up.uint64(.mid) }
        let upper = String(upperMid)
        for i in replies.indices { replies[i].member.isUploader = replies[i].member.mid == upper }
    }
}

extension BiliAPI {
    static let commentReplies = apiBase + "/x/v2/reply/reply"
    static let commentAdd = apiBase + "/x/v2/reply/add"
    static let danmakuPost = apiBase + "/x/v2/dm/post"
    static let liveDanmakuSend = "https://api.live.bilibili.com/msg/send"
    static let commentAction = apiBase + "/x/v2/reply/action"
    static let danmakuThumbUp = apiBase + "/x/v2/dm/thumbup/add"

    private static func requireCSRF() async throws -> String {
        let csrf = await BiliHTTP.shared.cookies.csrf
        guard !csrf.isEmpty else { throw BiliError(message: tr("wiliwili/home/common/no_login"), code: -101) }
        return csrf
    }

    /// 某条评论下的全部回复（楼中楼），按时间正序分页，`page` 从 1 开始。
    static func getSubReplies(oid: UInt64, root: UInt64, page: Int, type: Int = 1) async throws -> SubReplyPage {
        try await BiliHTTP.shared.getResult(
            commentReplies,
            [("oid", String(oid)), ("type", String(type)), ("root", String(root)), ("pn", String(page)), ("ps", "20")])
    }

    /// 发评论。`root` / `parent` 都为 0 是发在视频下；回复某条评论时 root 是所在的楼、parent 是被回复的那条。
    /// 返回服务端生成的这条评论（有的情况下不返回，例如进了审核）。
    static func addComment(oid: UInt64, message: String, root: UInt64 = 0, parent: UInt64 = 0, type: Int = 1) async throws
        -> Comment?
    {
        struct Wrapper: Decodable, Sendable { var reply: Comment? }
        var form: [(String, String)] = [
            ("oid", String(oid)), ("type", String(type)), ("message", message), ("plat", "1"),
        ]
        if root != 0 {
            form += [("root", String(root)), ("parent", String(parent == 0 ? root : parent))]
        }
        form.append(("csrf", try await requireCSRF()))
        let wrapper: Wrapper = try await BiliHTTP.shared.postFormResult(commentAdd, form)
        return wrapper.reply
    }

    /// 给评论点赞 / 取消。
    static func likeComment(oid: UInt64, rpid: UInt64, like: Bool, type: Int = 1) async throws {
        try await BiliHTTP.shared.postForm(
            commentAction,
            [("oid", String(oid)), ("type", String(type)), ("rpid", String(rpid)), ("action", like ? "1" : "0"),
             ("csrf", try await requireCSRF())])
    }

    /// 给一条弹幕点赞。
    static func likeDanmaku(cid: UInt64, dmid: String) async throws {
        try await BiliHTTP.shared.postForm(
            danmakuThumbUp,
            [("oid", String(cid)), ("dmid", dmid), ("op", "1"), ("platform", "web_player"), ("csrf", try await requireCSRF())])
    }

    /// 发一条普通滚动弹幕（白色、标准字号）。`progress` 是视频里的位置（秒）。
    static func sendDanmaku(cid: UInt64, bvid: String, text: String, progress: Double) async throws {
        var form: [(String, String)] = [
            ("type", "1"), ("oid", String(cid)), ("msg", text), ("progress", String(Int(max(0, progress) * 1000))),
            ("color", "16777215"), ("fontsize", "25"), ("pool", "0"), ("mode", "1"),
            ("rnd", String(Int(Date().timeIntervalSince1970 * 1_000_000))), ("plat", "1"),
        ]
        if !bvid.isEmpty { form.append(("bvid", bvid)) }
        form.append(("csrf", try await requireCSRF()))
        try await BiliHTTP.shared.postForm(danmakuPost, form)
    }

    /// 往直播间发一条普通滚动弹幕（白色、标准字号）。内容会发到当前登录的账号上。
    static func sendLiveDanmaku(roomID: Int, text: String) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason = LiveDanmakuSend.rejection(for: text) { throw BiliError(message: reason, code: -400) }
        let csrf = try await requireCSRF()
        let rnd = Int(Date().timeIntervalSince1970)
        try await BiliHTTP.shared.postForm(
            liveDanmakuSend, LiveDanmakuSend.form(roomID: roomID, text: text, csrf: csrf, rnd: rnd),
            referer: "https://live.bilibili.com/\(roomID)")
    }
}
