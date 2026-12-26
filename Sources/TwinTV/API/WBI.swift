import CryptoKit
import Foundation

/// WBI 签名，移植自 wiliwili `api/util/wbi.cpp`（依据 bilibili-API-collect 文档）。
enum WBI {
    /// 重排映射表，用于计算 mixin_key。
    static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
    ]

    /// 从 `https://i0.hdslb.com/bfs/wbi/7cd0...077c.png` 中取出 `7cd0...077c`。
    static func extractKey(fromURL url: String) -> String {
        guard let slash = url.lastIndex(of: "/"), let dot = url.lastIndex(of: "."), slash < dot else {
            return ""
        }
        return String(url[url.index(after: slash)..<dot])
    }

    /// img_key 与 sub_key 拼接后按映射表重排，取前 32 位。
    static func mixinKey(imgKey: String, subKey: String) -> String {
        let raw = Array(imgKey + subKey)
        guard raw.count >= 64 else { return "" }
        return String(mixinKeyEncTab.prefix(32).map { raw[$0] })
    }

    /// 加上 `wts`，按键名排序、过滤 `!'()*` 后拼成待签名串，`w_rid = md5(query + mixinKey)`。
    ///
    /// 上游对 cpr 编码后的参数串排序；这里先按同样的规则编码再排序，结果一致。
    static func sign(
        _ parameters: [(String, String)], mixinKey: String, now: Date = Date()
    ) -> [(String, String)] {
        var params = parameters
        params.append(("wts", String(Int(now.timeIntervalSince1970))))
        let filtered: [(String, String)] = params.map { key, value in
            (key, value.filter { !"!'()*".contains($0) })
        }
        let sorted = filtered.sorted { $0.0 < $1.0 }
        let query = encodeQuery(sorted)
        let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        return sorted + [("w_rid", wRid)]
    }

    /// 与 curl_easy_escape 相同的编码：只保留 RFC 3986 的 unreserved 字符。
    static func encodeQuery(_ parameters: [(String, String)]) -> String {
        parameters.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    private static let unreserved: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }
}

/// 缓存的 WBI 口令，对应上游 `updateWbiKeys` 里的全局 `g_mixin_key` 与 `g_last_update_time`。
///
/// 与上游一致：距上次更新不足 1 小时且已有口令时直接复用；否则请求 `/x/web-interface/nav` 读取
/// `wbi_img`。并发的多个请求共享同一次刷新，不会重复请求 nav。
actor WBIKeyStore {
    private var key = ""
    private var updatedAt = Date.distantPast
    private var refreshing: Task<String, Error>?

    /// 上游的刷新间隔：3600 秒。
    private static let refreshInterval: TimeInterval = 3600

    func mixinKey(using http: BiliHTTP) async throws -> String {
        if !key.isEmpty, Date().timeIntervalSince(updatedAt) < Self.refreshInterval {
            return key
        }
        if let refreshing {
            return try await refreshing.value
        }
        let task = Task<String, Error> {
            let data: Data
            do {
                data = try await http.get(BiliAPI.nav)
            } catch {
                if error.isCancellation || error is URLError { throw error }
                throw BiliError(message: "暂时无法获取接口签名，请稍后重试。", code: -412)
            }
            // nav 在未登录时 code 为 -101，但 data.wbi_img 仍然存在，所以不走通用外层解析。
            struct Nav: Decodable {
                struct DataBody: Decodable {
                    struct Img: Decodable {
                        let img_url: String
                        let sub_url: String
                    }
                    let wbi_img: Img
                }
                let data: DataBody
            }
            guard let nav = try? JSONDecoder().decode(Nav.self, from: data) else {
                throw BiliError(message: "WBI签名失败", code: -412)
            }
            let mixin = WBI.mixinKey(
                imgKey: WBI.extractKey(fromURL: nav.data.wbi_img.img_url),
                subKey: WBI.extractKey(fromURL: nav.data.wbi_img.sub_url))
            guard !mixin.isEmpty else { throw BiliError(message: "WBI签名失败", code: -412) }
            return mixin
        }
        refreshing = task
        defer { refreshing = nil }
        let value = try await task.value
        key = value
        updatedAt = Date()
        return value
    }
}
