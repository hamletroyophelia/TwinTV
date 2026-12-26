import Foundation

/// 统一链接与编号解析器：支持哔哩哔哩 / YouTube 网页链接、BV 号、番剧 ss / ep 号以及 `twintv://` 自定义协议，
/// 用于 `.onOpenURL`、全局「打开链接（⌘O）」与搜索框直达播放。
enum LinkRouter {
    struct Match: Equatable, Sendable {
        let target: VideoCardItem.Target
        let label: String
        var startTime: Double?
        var part: Int?

        fileprivate var acceptsPart: Bool {
            switch target {
            case .video: return true
            case .web(let url): return BiliShortLink.canonical(url) != nil
            default: return false
            }
        }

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
                target: target, startTime: startTime, initialPart: part
            )
        }
    }

    static func parse(_ raw: String) -> Match? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 8192 else { return nil }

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

        if let episode = episode(trimmed) { return episode }

        // The mobile share sheet prefixes a title. Only extract a single unambiguous short link.
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        if tokens.count > 1 {
            let candidates = tokens.compactMap { token -> URL? in
                guard let url = URL(string: String(token)), BiliShortLink.canonical(url) != nil else { return nil }
                return url
            }
            if candidates.count == 1 { return parse(candidates[0]) }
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
        guard url.absoluteString.utf8.count <= 8192, var match = destination(url) else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        if match.acceptsPart,
           let value = items.first(where: { $0.name == "p" })?.value, let page = Int(value), page > 0 {
            match.part = page
        }
        if case .live = match.target { return match }
        let keys = ["t", "start", "time_continue"]
        let time = keys.compactMap { name in items.first(where: { $0.name == name })?.value }.first
        let fragment = components?.fragment.flatMap { $0.hasPrefix("t=") ? String($0.dropFirst(2)) : nil }
        if let text = time ?? fragment, let seconds = timestamp(text) { match.startTime = seconds }
        return match
    }

    static func timestamp(_ text: String) -> Double? {
        guard !text.isEmpty, text.utf8.count <= 20 else { return nil }
        if text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
           let seconds = Double(text), seconds.isFinite, (0...604800).contains(seconds) { return seconds }
        var result = 0.0, previous = 3601.0
        var buffer = ""
        for char in text.lowercased() {
            if char.isASCII && char.isNumber { buffer.append(char); continue }
            guard let value = Double(buffer), let factor = ["h": 3600.0, "m": 60, "s": 1][String(char)],
                  factor < previous else { return nil }
            previous = factor
            result += value * factor
            buffer = ""
        }
        return buffer.isEmpty && result <= 604800 ? result : nil
    }

    private static func episode(_ token: String) -> Match? {
        let digits = token.dropFirst(2)
        guard token.lowercased().hasPrefix("ep"), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let id = UInt64(digits), id > 0 else { return nil }
        // The sharing URL has no season ID. The season API resolves it from the episode.
        return Match(target: .season(id: 0, epID: id), label: "哔哩哔哩剧集 ep\(id)")
    }

    private static func destination(_ url: URL) -> Match? {
        let scheme = url.scheme?.lowercased() ?? ""

        guard url.user == nil, url.password == nil, url.port == nil else { return nil }

        // twintv:// 自定义协议
        if scheme == "twintv" {
            return parseCustomScheme(url)
        }

        guard scheme == "http" || scheme == "https", let host = url.host?.lowercased() else {
            return nil
        }

        if let clean = BiliShortLink.canonical(url) {
            return Match(target: .web(clean), label: "哔哩哔哩短链接")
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
                if let episode = episode(token) { return episode }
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
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("twintv:") else { return nil }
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
