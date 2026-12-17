import Foundation

/// 对应 `UserResult`（`/x/space/myinfo`）：当前登录用户。
struct MyInfo: Decodable, Sendable, Hashable {
    var mid: UInt64 = 0
    var name = ""
    var face = ""
    var sign = ""
    var level = 0
    var following = 0
    var follower = 0
    var coins: Double = 0

    enum CodingKeys: String, CodingKey { case mid, name, face, sign, level, following, follower, coins }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mid = c.uint64(.mid)
        name = c.string(.name)
        face = c.string(.face)
        sign = c.string(.sign)
        level = c.int(.level)
        following = c.int(.following)
        follower = c.int(.follower)
        coins = (try? c.decodeIfPresent(Double.self, forKey: .coins)) ?? 0
    }
}

/// 扫码登录的状态，对应上游 `LoginInfo`。
enum LoginStatus: Equatable, Sendable {
    case success([String: String])
    case needScan
    case needConfirm
    case expired
    case error(String)
}

extension BiliAPI {
    static let passBase = "https://passport.bilibili.com"
    static let qrLoginURLV2 = passBase + "/x/passport-login/web/qrcode/generate"
    static let qrLoginInfoV2 = passBase + "/x/passport-login/web/qrcode/poll"
    static let myInfo = apiBase + "/x/space/myinfo"

    /// 上游 `BILIBILI_APP_KEY`，轮询登录时放在 Cookie 里。
    static let appKey = "aa1e74ee4874176e"

    /// 获取登录二维码，对应上游 `get_login_url_v2`：返回二维码内容与轮询用的 key。
    static func getLoginURL() async throws -> (url: String, key: String) {
        struct Token: Decodable, Sendable {
            let url: String
            let qrcode_key: String
        }
        let token: Token = try await BiliHTTP.shared.getResult(qrLoginURLV2, [("source", "main_electron_pc")])
        return (token.url, token.qrcode_key)
    }

    /// 轮询扫码状态，对应上游 `get_login_info_v2`。成功时从 Set-Cookie 取出登录 Cookie，
    /// 并与上游一样补上新的 `_uuid` 与 `buvid3`。
    static func pollLogin(key: String, deviceID: String) async throws -> LoginStatus {
        let uuid = Self.randomUUIDInfoc()
        let (data, response) = try await BiliHTTP.shared.getRaw(
            qrLoginInfoV2, [("qrcode_key", key), ("source", "main_electron_pc")],
            cookieOverride: [
                "appkey": appKey, "mobi_app": "pc_electron", "device": "mac", "innersign": "0", "buvid3": uuid,
                "device_id": deviceID, "device_name": Host.current().localizedName ?? "Mac",
            ])
        struct Poll: Decodable { struct D: Decodable { let code: Int; let message: String? }; let data: D }
        guard let poll = try? JSONDecoder().decode(Poll.self, from: data) else {
            return .error("API error")
        }
        switch poll.data.code {
        case 0:
            var cookies: [String: String] = ["_uuid": uuid, "buvid3": CookieStore.randomHex(32)]
            let headers = response.allHeaderFields as? [String: String] ?? [:]
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: response.url!) {
                cookies[cookie.name] = cookie.value
            }
            return .success(cookies)
        case 86101: return .needScan
        case 86090: return .needConfirm
        case 86038: return .expired
        default: return .error(poll.data.message ?? "\(poll.data.code)")
        }
    }

    /// 当前用户信息，对应上游 `get_my_info`。
    static func getMyInfo() async throws -> MyInfo {
        try await BiliHTTP.shared.getResult(myInfo)
    }

    /// 上游 `genRandomUuid`：8-4-4-4-17 位十六进制后接 infoc。
    static func randomUUIDInfoc() -> String {
        func hex(_ n: Int) -> String { CookieStore.randomHex(n) }
        return "\(hex(8))-\(hex(4))-\(hex(4))-\(hex(4))-\(hex(17))infoc"
    }
}
