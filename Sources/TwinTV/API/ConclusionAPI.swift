import Foundation

/// B 站官方「AI 视频总结」（/x/web-interface/view/conclusion/get，WBI 签名）：一段摘要 + 带时间点的提纲。
/// 视频没有总结时 data.code 不为 0，返回 nil。
struct VideoConclusion: Sendable, Equatable {
    struct Part: Sendable, Equatable, Hashable {
        var timestamp: Double
        var content: String
    }
    struct Section: Sendable, Equatable, Hashable {
        var title: String
        var timestamp: Double
        var parts: [Part]
    }
    var summary: String
    var outline: [Section]
}

extension BiliAPI {
    static let conclusionURL = apiBase + "/x/web-interface/view/conclusion/get"

    /// 仅对服务端按需生成超时（-504）、服务端 5xx 或瞬时网络错误重试；未登录（-101）或参数/权限错误立即返回。
    static func shouldRetryConclusionError(_ error: Error) -> Bool {
        if let bili = error as? BiliError {
            return bili.code == -504 || bili.code == -500 || bili.code == -1 || bili.code >= 500
        }
        return error is URLError
    }

    static func getConclusion(bvid: String, cid: UInt64, upMid: UInt64) async -> VideoConclusion? {
        struct Payload: Decodable, Sendable {
            struct Model: Decodable, Sendable {
                struct Outline: Decodable, Sendable {
                    struct Part: Decodable, Sendable { var timestamp: Double?; var content: String? }
                    var title: String?
                    var timestamp: Double?
                    var part_outline: [Part]?
                }
                var summary: String?
                var outline: [Outline]?
            }
            var code: Int?
            var model_result: Model?
        }
        guard !bvid.isEmpty, cid != 0 else { return nil }
        // 总结在服务端按需生成：第一次常返回 -504（超时），稍等重试；非瞬时错误直接放弃。
        var payload: Payload?
        for attempt in 0..<3 {
            do {
                payload = try await BiliHTTP.shared.getResultWithWbi(
                    conclusionURL,
                    [("bvid", bvid), ("cid", String(cid)), ("up_mid", String(upMid)), ("web_location", "333.788")])
                break
            } catch {
                NSLog("[Conclusion] %@ attempt %d error: %@", bvid, attempt, String(describing: error))
                guard shouldRetryConclusionError(error), attempt < 2 else { break }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        guard let p = payload else { return nil }
        guard p.code == 0, let model = p.model_result else { return nil }
        let summary = (model.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let outline = (model.outline ?? []).map { o in
            VideoConclusion.Section(
                title: o.title ?? "", timestamp: o.timestamp ?? 0,
                parts: (o.part_outline ?? []).compactMap { part in
                    guard let c = part.content, !c.isEmpty else { return nil }
                    return VideoConclusion.Part(timestamp: part.timestamp ?? 0, content: c)
                })
        }
        guard !summary.isEmpty || !outline.isEmpty else { return nil }
        return VideoConclusion(summary: summary, outline: outline)
    }
}
