import Foundation

/// 统一链接与编号解析器：支持哔哩哔哩 / YouTube 网页链接、BV 号、番剧 ss 号以及 `twintv://` 自定义协议，
/// 用于 `.onOpenURL`、全局「打开链接（⌘O）」与搜索框直达播放。
enum LinkRouter {
    struct Match: Equatable, Sendable {
        let target: VideoCardItem.Target
        let label: String

        var cardItem: VideoCardItem {
            VideoCardItem(
                id: "link-\(UUID().uuidString)",
                cover: nil,
                title: label,
                author: "",
                viewCount: "",
                danmakuCount: "",
                rightBottomBadge: "",
                reason: "",
                promotionMark: nil,
                target: target
            )
        }
    }

    static func parse(_ raw: String) -> Match? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. 裸 BV 号（BV + 10 位字母数字）
        if isValidBVID(trimmed) {
            return Match(target: .video(bvid: trimmed), label: "哔哩哔哩视频 \(trimmed)")
        }

        // 2. 裸番剧 ss 号（如 ss12345）
        if trimmed.lowercased().hasPrefix("ss"),
            let sid = UInt64(trimmed.dropFirst(2)), sid > 0
        {
            return Match(target: .season(id: sid, epID: nil), label: "哔哩哔哩番剧 ss\(sid)")
        }

        // 3. 完整 URL 或无协议头的常见域名
        if let url = URL(string: trimmed), url.scheme != nil {
            return parse(url)
        }
        if !trimmed.contains(" "),
            trimmed.contains("."),
            let url = URL(string: "https://" + trimmed)
        {
            return parse(url)
        }
        return nil
    }

    static func parse(_ url: URL) -> Match? {
        let scheme = url.scheme?.lowercased() ?? ""

        // twintv:// 自定义协议
        if scheme == "twintv" {
            return parseCustomScheme(url)
        }

        guard scheme == "http" || scheme == "https", let host = url.host?.lowercased() else {
            return nil
        }

        // YouTube 链接
        if let ytID = YouTubeAPI.extractVideoID(from: url) {
            return Match(target: .youtube(id: ytID), label: "YouTube 视频 \(ytID)")
        }

        // 哔哩哔哩直播：live.bilibili.com/<roomID>
        if host == "live.bilibili.com" {
            let parts = url.pathComponents.dropFirst().filter { !$0.isEmpty }
            if let first = parts.first, let roomID = Int(first), roomID > 0 {
                return Match(target: .live(roomID: roomID), label: "哔哩哔哩直播间 \(roomID)")
            }
            return nil
        }

        // 哔哩哔哩主站 / 移动站
        if host == "bilibili.com" || host.hasSuffix(".bilibili.com") {
            let parts = url.pathComponents.dropFirst().filter { !$0.isEmpty }
            // /video/BV...
            if let idx = parts.firstIndex(of: "video"), idx + 1 < parts.count {
                let candidate = parts[idx + 1]
                if isValidBVID(candidate) {
                    return Match(target: .video(bvid: candidate), label: "哔哩哔哩视频 \(candidate)")
                }
            }
            // /bangumi/play/ss12345
            if let idx = parts.firstIndex(of: "play"), idx + 1 < parts.count {
                let token = parts[idx + 1].lowercased()
                if token.hasPrefix("ss"), let sid = UInt64(token.dropFirst(2)), sid > 0 {
                    return Match(target: .season(id: sid, epID: nil), label: "哔哩哔哩番剧 ss\(sid)")
                }
            }
            // 兜底：路径里任意段包含合法 BV 号
            if let bv = parts.first(where: { isValidBVID($0) }) {
                return Match(target: .video(bvid: bv), label: "哔哩哔哩视频 \(bv)")
            }
        }

        return nil
    }

    private static func parseCustomScheme(_ url: URL) -> Match? {
        let host = url.host?.lowercased() ?? ""
        let parts = url.pathComponents.dropFirst().filter { !$0.isEmpty }
        switch host {
        case "video":
            guard let bvid = parts.first, isValidBVID(bvid) else { return nil }
            return Match(target: .video(bvid: bvid), label: "哔哩哔哩视频 \(bvid)")
        case "season":
            guard let sidStr = parts.first, let sid = UInt64(sidStr), sid > 0 else { return nil }
            let epID = parts.count > 1 ? UInt64(parts[1]) : nil
            return Match(target: .season(id: sid, epID: epID), label: "哔哩哔哩番剧 ss\(sid)")
        case "live":
            guard let idStr = parts.first, let roomID = Int(idStr), roomID > 0 else { return nil }
            return Match(target: .live(roomID: roomID), label: "哔哩哔哩直播间 \(roomID)")
        case "youtube":
            guard let ytID = parts.first, YouTubeAPI.isValidVideoID(ytID) else { return nil }
            return Match(target: .youtube(id: ytID), label: "YouTube 视频 \(ytID)")
        case "open":
            guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value
            else { return nil }
            return parse(raw)
        default:
            return nil
        }
    }

    static func isValidBVID(_ text: String) -> Bool {
        guard text.hasPrefix("BV"), text.count == 12 else { return false }
        return text.dropFirst(2).unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }
}
