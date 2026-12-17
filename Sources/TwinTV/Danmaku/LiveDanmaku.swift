import Foundation

/// 直播弹幕发送：普通白色滚动弹幕。字数先在本地拦住，真正发出去仍由接口按账号等级决定。
enum LiveDanmakuSend {
    static let maxLength = 40

    static func rejection(for raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "内容不能为空" }
        if text.count > maxLength { return "直播弹幕最多 \(maxLength) 个字" }
        return nil
    }

    /// `/msg/send` 的表单。`rnd` 用秒级时间戳，和网页端一致。
    static func form(roomID: Int, text: String, csrf: String, rnd: Int) -> [(String, String)] {
        [
            ("bubble", "0"), ("msg", text), ("color", "16777215"), ("mode", "1"), ("fontsize", "25"),
            ("rnd", String(rnd)), ("roomid", String(roomID)), ("csrf", csrf), ("csrf_token", csrf),
        ]
    }
}

/// 自己刚发出的句子。WebSocket 会把同一条再推回来，这里记下原文，回声不再画第二次。
struct LiveDanmakuEcho: Equatable, Sendable {
    private(set) var pending: [String] = []

    mutating func note(_ text: String) {
        pending.append(text)
        if pending.count > 8 { pending.removeFirst(pending.count - 8) }
    }

    mutating func revoke(_ text: String) {
        if let index = pending.lastIndex(of: text) { pending.remove(at: index) }
    }

    /// 用户名对得上（还没拿到自己的名字时，同一句也先算回声）就吃掉一条待确认。
    mutating func consume(text: String, user: String, me: String) -> Bool {
        guard me.isEmpty || user == me else { return false }
        guard let index = pending.firstIndex(of: text) else { return false }
        pending.remove(at: index)
        return true
    }
}

/// 一条直播弹幕（DANMU_MSG）。
struct LiveDanmakuMessage: Identifiable, Sendable, Hashable {
    let id = UUID()
    let user: String
    let text: String
    let color: Int
    /// 3 = 舰长，2 = 提督，1 = 总督，0 = 无。
    let guardLevel: Int
    /// 发送者头像（DANMU_MSG 的 info[0][15].user.base.face；取不到时为空）。
    var face: String = ""
    /// 额外徽标（YouTube：主播 / 管理员 / 会员 / Super Chat 金额），空表示没有。
    var badge: String = ""
    /// 徽标底色（ARGB）。
    var badgeColor: Int = 0
}

/// 直播弹幕重连策略：失败时轮换 `host_list` 节点并按指数退避（1 → 2 → 4 → 8 → 15 秒），连上后重置。
struct LiveDanmakuReconnectPolicy: Sendable {
    let maxDelay: TimeInterval
    private(set) var attempt = 0

    init(maxDelay: TimeInterval = 15) {
        self.maxDelay = maxDelay
    }

    func hostIndex(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return attempt % count
    }

    mutating func nextDelay() -> TimeInterval {
        let delay = min(maxDelay, pow(2.0, Double(min(attempt, 10))))
        attempt += 1
        return delay
    }

    mutating func reset() {
        attempt = 0
    }
}

/// 直播弹幕连接，移植自 wiliwili `LiveDanmaku`（`source/api/danmaku_live.cpp`，原版用 mongoose）：
/// 1. `getDanmuInfo`（WBI 签名）取 token 与服务器列表；
/// 2. WebSocket 连上后发认证包（op 7，protover 2 = zlib 压缩），之后每 30 秒发心跳（op 2）；
/// 3. op 5 是消息：zlib 解压后里面可能有多个包，逐个取出 JSON，按 cmd 处理（这里只处理 DANMU_MSG）；
/// 4. 断线或节点失败时清理心跳与旧连接，轮换备用节点并按指数退避自动重连。
///
/// 包头 16 字节，大端：总长度(4) 头长度(2)=16 协议版本(2) 操作码(4) 序号(4)=1。
/// owner 是直播播放页；`stop()` 取消心跳与连接。回调在主线程调用。
@MainActor
final class LiveDanmakuClient {
    private var task: URLSessionWebSocketTask?
    private var heartbeat: Task<Void, Never>?
    private var receiving: Task<Void, Never>?
    var onMessage: ((LiveDanmakuMessage) -> Void)?

    func start(roomID: Int) {
        stop()
        receiving = Task { [weak self] in
            var policy = LiveDanmakuReconnectPolicy()
            var cachedInfo: LiveDanmakuInfo?
            await Self.ensureOfficialBuvid()
            while !Task.isCancelled {
                do {
                    let info: LiveDanmakuInfo
                    if let existing = cachedInfo, !existing.hosts.isEmpty {
                        info = existing
                    } else {
                        let fetched = try await BiliAPI.getLiveDanmakuInfo(roomID: roomID)
                        cachedInfo = fetched
                        info = fetched
                    }
                    guard !info.hosts.isEmpty else { break }
                    let host = info.hosts[policy.hostIndex(count: info.hosts.count)]
                    guard let url = URL(string: "wss://\(host.host):\(host.wssPort)/sub") else { break }

                    let ws = NetClient.api.webSocketTask(with: url)
                    self?.task = ws
                    ws.resume()
                    defer {
                        self?.heartbeat?.cancel()
                        self?.heartbeat = nil
                        ws.cancel(with: .goingAway, reason: nil)
                        if self?.task === ws { self?.task = nil }
                    }
                    let uid = UInt64(await BiliHTTP.shared.cookies.userID) ?? 0
                    let buvid = await BiliHTTP.shared.cookies.value("buvid3") ?? ""
                    let auth: [String: Any] = [
                        "uid": uid, "roomid": roomID, "protover": 2, "buvid": buvid, "platform": "web", "type": 2,
                        "key": info.token,
                    ]
                    let body = try JSONSerialization.data(withJSONObject: auth)
                    try await ws.send(.data(Self.packet(op: 7, body: body)))
                    self?.startHeartbeat(for: ws)
                    var receivedAny = false
                    while !Task.isCancelled {
                        let message = try await ws.receive()
                        if !receivedAny {
                            receivedAny = true
                            policy.reset()
                        }
                        if case .data(let data) = message {
                            for msg in Self.parse(data) { self?.onMessage?(msg) }
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { break }
                    NSLog("[LiveDanmaku] disconnected, will reconnect: %@", String(describing: error))
                    // 轮完一圈节点后重新拉一次 token 与节点列表（token 可能已过期）。
                    if let count = cachedInfo?.hosts.count, count > 0, (policy.attempt + 1).isMultiple(of: count) {
                        cachedInfo = nil
                    }
                    let delay = policy.nextDelay()
                    try? await Task.sleep(for: .seconds(delay))
                }
            }
        }
    }

    /// 弹幕服务器不给无效 buvid 的连接推送 DANMU_MSG。本地随机生成的 buvid3（无连字符）换成
    /// B 站官方 `/x/frontend/finger/spi` 下发的 buvid3 / buvid4（不伪造任何指纹参数）。
    static func ensureOfficialBuvid() async {
        let current = await BiliHTTP.shared.cookies.value("buvid3") ?? ""
        guard !current.contains("-") else { return }
        struct SPI: Decodable { let data: Payload?; struct Payload: Decodable { let b_3: String?; let b_4: String? } }
        guard let raw = try? await BiliHTTP.shared.get("https://api.bilibili.com/x/frontend/finger/spi"),
            let spi = try? JSONDecoder().decode(SPI.self, from: raw), let b3 = spi.data?.b_3, !b3.isEmpty
        else { return }
        var values = ["buvid3": b3]
        if let b4 = spi.data?.b_4, !b4.isEmpty { values["buvid4"] = b4 }
        await BiliHTTP.shared.cookies.set(values)
    }

    private func startHeartbeat(for ws: URLSessionWebSocketTask) {
        heartbeat?.cancel()
        heartbeat = Task {
            while !Task.isCancelled {
                try? await ws.send(.data(Self.packet(op: 2, body: Data())))
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        receiving?.cancel()
        receiving = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    // MARK: - 协议

    nonisolated static func packet(op: UInt32, body: Data) -> Data {
        var d = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        put32(UInt32(16 + body.count))
        put16(16)
        put16(1)
        put32(op)
        put32(1)
        d.append(body)
        return d
    }

    /// 拆包；版本 2 的消息体是 zlib，解压后递归拆包。
    nonisolated static func parse(_ data: Data) -> [LiveDanmakuMessage] {
        var result: [LiveDanmakuMessage] = []
        var offset = data.startIndex
        while offset + 16 <= data.endIndex {
            let length = Int(readBE32(data, offset))
            let headerLen = Int(readBE16(data, offset + 4))
            let version = readBE16(data, offset + 6)
            let op = readBE32(data, offset + 8)
            guard length >= headerLen, offset + length <= data.endIndex else { break }
            let body = data.subdata(in: (offset + headerLen)..<(offset + length))
            if op == 5 {
                if version == 2, let inflated = zlibInflate(body) {
                    result += parse(inflated)
                } else if version == 0 || version == 1 {
                    if let msg = decodeDanmu(body) { result.append(msg) }
                }
            }
            offset += length
        }
        return result
    }

    /// DANMU_MSG：info[1] 正文，info[0][3] 颜色，info[2][1] 用户名，info[3] 粉丝牌 / info[7] 大航海等级。
    nonisolated static func decodeDanmu(_ body: Data) -> LiveDanmakuMessage? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            (json["cmd"] as? String)?.hasPrefix("DANMU_MSG") == true,
            let info = json["info"] as? [Any], info.count > 2,
            let text = info[1] as? String
        else { return nil }
        let attrs = info[0] as? [Any] ?? []
        let color = attrs.count > 3 ? (attrs[3] as? Int ?? 0xFFFFFF) : 0xFFFFFF
        let user = (info[2] as? [Any]).flatMap { $0.count > 1 ? $0[1] as? String : nil } ?? ""
        let guardLevel = info.count > 7 ? (info[7] as? Int ?? 0) : 0
        var face = ""
        if attrs.count > 15, let extra = attrs[15] as? [String: Any],
            let u = extra["user"] as? [String: Any], let base = u["base"] as? [String: Any]
        {
            face = base["face"] as? String ?? ""
        }
        return LiveDanmakuMessage(user: user, text: text, color: color, guardLevel: guardLevel, face: face)
    }

    nonisolated static func readBE32(_ d: Data, _ i: Int) -> UInt32 {
        UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3])
    }

    private nonisolated static func readBE16(_ d: Data, _ i: Int) -> UInt16 {
        UInt16(d[i]) << 8 | UInt16(d[i + 1])
    }

    /// zlib（带 2 字节头、4 字节校验尾）→ 原始 deflate，交给系统解压（`NSData.decompressed(.zlib)` 只认原始 deflate）。
    private nonisolated static func zlibInflate(_ data: Data) -> Data? {
        guard data.count > 6 else { return nil }
        let raw = data.subdata(in: (data.startIndex + 2)..<(data.endIndex - 4))
        return try? (raw as NSData).decompressed(using: .zlib) as Data
    }
}

/// `getDanmuInfo` 的结果，对应上游 `LiveDanmakuinfo`。
struct LiveDanmakuInfo: Decodable, Sendable {
    struct Host: Decodable, Sendable {
        var host = ""
        var wssPort = 443
        enum CodingKeys: String, CodingKey { case host, wss_port }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            host = c.string(.host)
            wssPort = c.int(.wss_port, default: 443)
        }
    }

    var token = ""
    var hosts: [Host] = []

    enum CodingKeys: String, CodingKey { case token, host_list }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = c.string(.token)
        hosts = c.list(.host_list)
    }
}

extension BiliAPI {
    static let liveDanmakuInfo = liveBase + "/xlive/web-room/v1/index/getDanmuInfo"

    /// 对应上游 `get_live_danmaku_info(roomid)`（WBI 签名）。
    static func getLiveDanmakuInfo(roomID: Int) async throws -> LiveDanmakuInfo {
        try await BiliHTTP.shared.getResultWithWbi(liveDanmakuInfo, [("type", "0"), ("id", String(roomID))])
    }
}
