import Foundation

/// 一行歌词 / 双语字幕条目。
struct LyricLine: Identifiable, Equatable, Sendable {
    let id: Int
    let time: Double
    let endTime: Double?
    let text: String
    let translation: String?
}

/// 歌词与双语字幕显示模式。
enum LyricDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case bilingual
    case original
    case translation

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bilingual: "双语"
        case .original: "原文"
        case .translation: "译文"
        }
    }
}

enum LyricSource: String, Equatable, Sendable {
    case subtitles
    case online
    case imported
    case none

    var label: String {
        switch self {
        case .subtitles: "视频字幕"
        case .online: "在线歌词"
        case .imported: "本地 LRC"
        case .none: "暂无歌词"
        }
    }
}

/// 同步歌词 / 双语字幕文档：支持 LRC 解析、视频双语字幕对齐、二分查找当前行与时间偏移。
struct LyricsDocument: Equatable, Sendable {
    var lines: [LyricLine] = []
    var source: LyricSource = .none
    var title: String = ""
    var artist: String = ""
    var isSynced: Bool = true

    var isEmpty: Bool { lines.isEmpty }
    var hasTranslations: Bool { lines.contains { !($0.translation ?? "").isEmpty } }

    /// 按时间二分查找当前高亮行索引（带时间偏移，正值让歌词提前显示）。
    func activeLineIndex(at time: Double, offset: Double = 0) -> Int? {
        guard isSynced, !lines.isEmpty else { return nil }
        let target = time + offset
        guard target >= lines[0].time - 0.15 else { return nil }
        var lo = 0
        var hi = lines.count - 1
        var answer: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= target + 0.15 {
                answer = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        if let idx = answer, let end = lines[idx].endTime, target > end + 0.4 {
            return nil
        }
        return answer
    }

    func activeLine(at time: Double, offset: Double = 0) -> LyricLine? {
        activeLineIndex(at: time, offset: offset).map { lines[$0] }
    }

    // MARK: - LRC 解析（支持多时间戳与同时间戳双语配对）

    private static let lrcTagRegex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)

    static func parseLRC(
        _ raw: String,
        title: String = "",
        artist: String = "",
        source: LyricSource = .online
    ) -> LyricsDocument {
        var entries: [(time: Double, order: Int, text: String)] = []
        var order = 0
        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let ns = trimmed as NSString
            let matches = lrcTagRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let text = ns.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for match in matches {
                let minStr = ns.substring(with: match.range(at: 1))
                let secStr = ns.substring(with: match.range(at: 2))
                let fracRange = match.range(at: 3)
                let minutes = Double(minStr) ?? 0
                let seconds = Double(secStr) ?? 0
                var frac = 0.0
                if fracRange.location != NSNotFound {
                    let fracStr = ns.substring(with: fracRange)
                    let val = Double(fracStr) ?? 0
                    frac = fracStr.count == 3 ? val / 1000.0 : (fracStr.count == 2 ? val / 100.0 : val / 10.0)
                }
                entries.append((minutes * 60.0 + seconds + frac, order, text))
                order += 1
            }
        }

        guard !entries.isEmpty else {
            // 纯文本无时间戳歌词回退
            let plain = raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !($0.hasPrefix("[") && $0.hasSuffix("]")) }
            let lines = plain.enumerated().map { LyricLine(id: $0.offset, time: 0, endTime: nil, text: $0.element, translation: nil) }
            return LyricsDocument(lines: lines, source: lines.isEmpty ? .none : source, title: title, artist: artist, isSynced: false)
        }

        entries.sort { lhs, rhs in
            if abs(lhs.time - rhs.time) > 0.001 { return lhs.time < rhs.time }
            return lhs.order < rhs.order
        }

        // 同时间戳（差值 <= 0.05s）的两行自动合并为双语（第一行原文，第二行译文）。
        var merged: [LyricLine] = []
        var i = 0
        while i < entries.count {
            let cur = entries[i]
            if i + 1 < entries.count, abs(entries[i + 1].time - cur.time) <= 0.05, entries[i + 1].text != cur.text {
                merged.append(LyricLine(
                    id: merged.count,
                    time: cur.time,
                    endTime: nil,
                    text: cur.text,
                    translation: entries[i + 1].text))
                i += 2
            } else {
                merged.append(LyricLine(
                    id: merged.count,
                    time: cur.time,
                    endTime: nil,
                    text: cur.text,
                    translation: nil))
                i += 1
            }
        }

        return LyricsDocument(lines: merged, source: source, title: title, artist: artist, isSynced: true)
    }

    // MARK: - 视频字幕转双语歌词 / 合并双语字幕轨

    /// 将主字幕与可选副字幕按时间对齐转为同步双语歌词文档。
    static func fromSubtitles(
        primary: SubtitleTrack,
        secondary: SubtitleTrack?,
        title: String = "",
        artist: String = ""
    ) -> LyricsDocument {
        let sortedPrimary = primary.lines
            .map { (from: $0.from, to: $0.to, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
            .sorted { $0.from < $1.from }

        let sortedSecondary = (secondary?.lines ?? [])
            .map { (from: $0.from, to: $0.to, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
            .sorted { $0.from < $1.from }

        var lines: [LyricLine] = []
        lines.reserveCapacity(sortedPrimary.count)
        for (idx, line) in sortedPrimary.enumerated() {
            var trans: String?
            if !sortedSecondary.isEmpty {
                let mid = (line.from + line.to) / 2.0
                if let match = sortedSecondary.min(by: { abs((($0.from + $0.to) / 2.0) - mid) < abs((($1.from + $1.to) / 2.0) - mid) }),
                   abs(((match.from + match.to) / 2.0) - mid) <= 1.8,
                   match.text != line.text
                {
                    trans = match.text
                }
            }
            lines.append(LyricLine(id: idx, time: line.from, endTime: line.to, text: line.text, translation: trans))
        }
        return LyricsDocument(
            lines: lines,
            source: lines.isEmpty ? .none : .subtitles,
            title: title,
            artist: artist,
            isSynced: true)
    }

    /// 把两条不同语言的原生字幕合并成一条 WebVTT 双语字幕轨（原文在上，译文在下）。
    static func mergeBilingualTrack(primary: SubtitleTrack, secondary: SubtitleTrack) -> SubtitleTrack {
        let doc = fromSubtitles(primary: primary, secondary: secondary)
        let mergedLines: [(from: Double, to: Double, text: String)] = doc.lines.map { line in
            let combined = if let trans = line.translation, !trans.isEmpty {
                "\(line.text)\n\(trans)"
            } else {
                line.text
            }
            return (line.time, line.endTime ?? (line.time + 3.0), combined)
        }
        return SubtitleTrack(
            name: "双语（\(primary.name) + \(secondary.name)）",
            language: "\(primary.language)-x-bilingual",
            lines: mergedLines)
    }

    /// 从一组字幕轨中自动挑选最佳主字幕与副字幕（用于双语歌词显示）。
    static func fromSubtitleTracks(_ tracks: [SubtitleTrack], title: String = "", artist: String = "") -> LyricsDocument? {
        let plain = tracks.filter { $0.translation == nil && !$0.lines.isEmpty && !$0.language.contains("-x-bilingual") }
        guard !plain.isEmpty else { return nil }
        let zh = plain.first { $0.language.hasPrefix("zh") }
        let foreign = plain.first { !$0.language.hasPrefix("zh") }
        if let foreign, let zh {
            // 外语原文在上，中文译文在下
            return fromSubtitles(primary: foreign, secondary: zh, title: title, artist: artist)
        }
        return fromSubtitles(primary: plain[0], secondary: plain.count > 1 ? plain[1] : nil, title: title, artist: artist)
    }
}

/// 在线歌词搜索候选结果（LDDC 多源聚合：网易云音乐 / 酷狗音乐 / LRCLIB / 本地 LDDC）。
struct LRCSearchHit: Identifiable, Equatable, Sendable {
    enum Provider: String, Equatable, Sendable {
        case netease = "网易云"
        case kugou = "酷狗"
        case lrclib = "LRCLIB"
        case localLDDC = "LDDC"
    }

    let id: String
    let provider: Provider
    let trackName: String
    let artistName: String
    let albumName: String
    let duration: Double
    let syncedLyrics: String?
    let translationLyrics: String?
    let plainLyrics: String?
    /// 酷狗等需要二次拉取歌词的凭据。
    let fetchMeta: String?

    var hasSynced: Bool { !(syncedLyrics ?? "").isEmpty || provider == .netease || provider == .kugou }
    var hasTranslation: Bool { !(translationLyrics ?? "").isEmpty }

    func toDocument() -> LyricsDocument {
        if let synced = syncedLyrics, !synced.isEmpty {
            if let trans = translationLyrics, !trans.isEmpty {
                return LyricsDocument.mergeLRC(
                    original: synced,
                    translation: trans,
                    title: trackName,
                    artist: artistName,
                    source: .online)
            }
            return LyricsDocument.parseLRC(synced, title: trackName, artist: artistName, source: .online)
        }
        return LyricsDocument.parseLRC(plainLyrics ?? "", title: trackName, artist: artistName, source: .online)
    }
}

extension LyricsDocument {
    /// 合并两条 LRC（原文 LRC + 译文 tlyric LRC），按时间对齐（差值 <= 0.6s）生成双语同步歌词。
    static func mergeLRC(
        original: String,
        translation: String,
        title: String = "",
        artist: String = "",
        source: LyricSource = .online
    ) -> LyricsDocument {
        let origDoc = parseLRC(original, title: title, artist: artist, source: source)
        let transDoc = parseLRC(translation, title: title, artist: artist, source: source)
        guard origDoc.isSynced, transDoc.isSynced, !transDoc.isEmpty else { return origDoc }
        var merged: [LyricLine] = []
        merged.reserveCapacity(origDoc.lines.count)
        for line in origDoc.lines {
            let match = transDoc.lines.min(by: { abs($0.time - line.time) < abs($1.time - line.time) })
            let transText: String? = if let match, abs(match.time - line.time) <= 0.6, match.text != line.text {
                match.text
            } else {
                line.translation
            }
            merged.append(LyricLine(
                id: merged.count,
                time: line.time,
                endTime: line.endTime,
                text: line.text,
                translation: transText))
        }
        return LyricsDocument(lines: merged, source: source, title: title, artist: artist, isSynced: true)
    }
}

/// LDDC 风格多源精准歌词引擎：并行检索网易云音乐（自带中文翻译 tlyric）、酷狗音乐、LRCLIB 与可选本地 LDDC 服务，
/// 按歌名相似度 + 歌手相似度 + 时长误差综合打分，大幅提升中/日/ACG/英文歌曲匹配准确率。
enum LyricsService {
    static let lddcEndpointKey = "lyrics.lddcEndpoint"

    private static let bracketRegex = try! NSRegularExpression(pattern: #"【[^】]*】|\[[^\]]*\]|\([^)]*\)|（[^）]*）"#)
    private static let bookTitleRegex = try! NSRegularExpression(pattern: #"《([^》]+)》"#)

    /// 从 B 站 / YouTube 标题中提取干净的歌名与歌手，去掉【官方MV】、[4K Hi-Res] 等修饰词。
    static func cleanTrackQuery(rawTitle: String, rawAuthor: String) -> (track: String, artist: String) {
        let ns = rawTitle as NSString
        // 1. 优先识别《歌名》
        if let match = bookTitleRegex.firstMatch(in: rawTitle, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges > 1
        {
            let book = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !book.isEmpty {
                return (book, cleanArtist(rawAuthor))
            }
        }
        // 2. 去掉方括号 / 圆括号标签
        let stripped = bracketRegex.stringByReplacingMatches(
            in: rawTitle,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " ")
            .replacingOccurrences(of: #"(?i)\b(official|music video|mv|lyric video|lyrics|4k|hi-res|hd|hq|live|full ver\.?|audio|pv)\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—|｜/")))

        // 3. 识别 "歌手 - 歌名" 格式
        for sep in [" - ", " – ", " — ", " / "] {
            let parts = stripped.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count == 2 {
                return (parts[1], parts[0])
            }
        }
        return (stripped.isEmpty ? rawTitle : stripped, cleanArtist(rawAuthor))
    }

    private static func cleanArtist(_ author: String) -> String {
        author
            .replacingOccurrences(of: " - Topic", with: "")
            .replacingOccurrences(of: "VEVO", with: "")
            .replacingOccurrences(of: "官方频道", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// LDDC 多因子匹配评分（0…1.5）：综合歌名相似度、歌手相似度、时长误差与双语/来源加分。
    static func matchScore(
        hit: LRCSearchHit,
        targetTrack: String,
        targetArtist: String,
        targetDuration: Double?
    ) -> Double {
        let titleSim = textSimilarity(hit.trackName, targetTrack)
        let artistSim = targetArtist.isEmpty ? 0.5 : textSimilarity(hit.artistName, targetArtist)
        var score = titleSim * 0.50 + artistSim * 0.25

        if let targetDuration, targetDuration > 10, hit.duration > 10 {
            let diff = abs(hit.duration - targetDuration)
            if diff <= 3 {
                score += 0.30
            } else if diff <= 10 {
                score += 0.18
            } else if diff <= 20 {
                score += 0.05
            } else if diff > 35 {
                score -= 0.25
            }
        }
        if hit.hasSynced { score += 0.12 }
        if hit.hasTranslation { score += 0.10 }
        if hit.provider == .netease { score += 0.06 }
        if hit.provider == .localLDDC { score += 0.12 }
        return score
    }

    private static func textSimilarity(_ a: String, _ b: String) -> Double {
        let na = a.lowercased().filter { $0.isLetter || $0.isNumber }
        let nb = b.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !na.isEmpty, !nb.isEmpty else { return 0 }
        if na == nb { return 1.0 }
        if na.contains(nb) || nb.contains(na) {
            return 0.78 + 0.22 * Double(min(na.count, nb.count)) / Double(max(na.count, nb.count))
        }
        let ga = bigrams(na), gb = bigrams(nb)
        guard !ga.isEmpty, !gb.isEmpty else { return 0 }
        let common = ga.intersection(gb).count
        return Double(common) / Double(ga.count + gb.count - common)
    }

    private static func bigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return [s] }
        var out = Set<String>()
        for i in 0..<(chars.count - 1) { out.insert(String([chars[i], chars[i + 1]])) }
        return out
    }

    // MARK: - 多源检索（LDDC 聚合：网易云 + 酷狗 + LRCLIB）

    /// 并行搜索多源歌词候选并按 LDDC 评分排序。
    static func searchOnline(query: String, targetArtist: String = "", duration: Double? = nil) async -> [LRCSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        async let netease = searchNetEase(query: q)
        async let kugou = searchKugou(query: q, duration: duration)
        async let lrclib = searchLRCLIB(query: q)
        let combined = await netease + kugou + lrclib
        return combined.sorted { a, b in
            matchScore(hit: a, targetTrack: q, targetArtist: targetArtist, targetDuration: duration)
                > matchScore(hit: b, targetTrack: q, targetArtist: targetArtist, targetDuration: duration)
        }
    }

    /// 选中某条候选后拉取完整同步/双语歌词（网易云与酷狗按需拉取完整 LRC + tlyric）。
    static func resolveLyrics(for hit: LRCSearchHit) async -> LyricsDocument {
        switch hit.provider {
        case .netease:
            if let songID = hit.fetchMeta, let doc = await fetchNetEaseLyrics(songID: songID, title: hit.trackName, artist: hit.artistName) {
                return doc
            }
            return hit.toDocument()
        case .kugou:
            if let meta = hit.fetchMeta {
                let parts = meta.split(separator: "|").map(String.init)
                if parts.count == 2, let doc = await fetchKugouLyrics(id: parts[0], accesskey: parts[1], title: hit.trackName, artist: hit.artistName) {
                    return doc
                }
            }
            return hit.toDocument()
        case .lrclib, .localLDDC:
            return hit.toDocument()
        }
    }

    /// 自动按视频标题、作者和时长通过 LDDC 多源聚合获取最匹配的同步/双语歌词。
    static func fetchOnline(title: String, artist: String, duration: Double?) async -> LyricsDocument? {
        let cleaned = cleanTrackQuery(rawTitle: title, rawAuthor: artist)
        let primaryQuery = cleaned.artist.isEmpty ? cleaned.track : "\(cleaned.track) \(cleaned.artist)"
        var hits = await searchOnline(query: primaryQuery, targetArtist: cleaned.artist, duration: duration)
        if hits.isEmpty, !cleaned.artist.isEmpty {
            hits = await searchOnline(query: cleaned.track, targetArtist: cleaned.artist, duration: duration)
        }
        for hit in hits.prefix(4) {
            let doc = await resolveLyrics(for: hit)
            if !doc.isEmpty { return doc }
        }
        return nil
    }

    // MARK: - 源 1：网易云音乐（支持原文 lrc + 中文翻译 tlyric 双语）

    private static func searchNetEase(query: String) async -> [LRCSearchHit] {
        var components = URLComponents(string: "https://music.163.com/api/search/get/web")
        components?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "6"),
        ]
        guard let url = components?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = await NetClient.fetch(req) else { return [] }
        return parseNetEaseSearch(data)
    }

    static func parseNetEaseSearch(_ data: Data) -> [LRCSearchHit] {
        struct Resp: Decodable {
            struct Result: Decodable {
                struct Song: Decodable {
                    struct Artist: Decodable { var name: String? }
                    struct Album: Decodable { var name: String? }
                    var id: Int?
                    var name: String?
                    var artists: [Artist]?
                    var album: Album?
                    var duration: Double?
                }
                var songs: [Song]?
            }
            var result: Result?
        }
        guard let resp = try? JSONDecoder().decode(Resp.self, from: data),
              let songs = resp.result?.songs
        else { return [] }
        return songs.compactMap { s in
            guard let id = s.id, let name = s.name, !name.isEmpty else { return nil }
            let artist = (s.artists ?? []).compactMap(\.name).joined(separator: " / ")
            return LRCSearchHit(
                id: "ne-\(id)",
                provider: .netease,
                trackName: name,
                artistName: artist,
                albumName: s.album?.name ?? "",
                duration: (s.duration ?? 0) / 1000.0,
                syncedLyrics: nil,
                translationLyrics: nil,
                plainLyrics: nil,
                fetchMeta: String(id))
        }
    }

    private static func fetchNetEaseLyrics(songID: String, title: String, artist: String) async -> LyricsDocument? {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")
        components?.queryItems = [
            URLQueryItem(name: "id", value: songID),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "tv", value: "1"),
        ]
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        guard let (data, _) = await NetClient.fetch(req) else { return nil }
        return parseNetEaseLyricPayload(data, title: title, artist: artist)
    }

    static func parseNetEaseLyricPayload(_ data: Data, title: String, artist: String) -> LyricsDocument? {
        struct Resp: Decodable {
            struct Block: Decodable { var lyric: String? }
            var lrc: Block?
            var tlyric: Block?
        }
        guard let resp = try? JSONDecoder().decode(Resp.self, from: data),
              let orig = resp.lrc?.lyric?.trimmingCharacters(in: .whitespacesAndNewlines),
              !orig.isEmpty
        else { return nil }
        let trans = resp.tlyric?.lyric?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trans.isEmpty {
            return LyricsDocument.mergeLRC(original: orig, translation: trans, title: title, artist: artist, source: .online)
        }
        return LyricsDocument.parseLRC(orig, title: title, artist: artist, source: .online)
    }

    // MARK: - 源 2：酷狗音乐（LDDC 核心中文/ACG 源）

    private static func searchKugou(query: String, duration: Double?) async -> [LRCSearchHit] {
        var components = URLComponents(string: "https://krcs.kugou.com/search")
        var items = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "mobi"),
            URLQueryItem(name: "keyword", value: query),
        ]
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration * 1000))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        guard let (data, _) = await NetClient.fetch(req) else { return [] }
        struct Resp: Decodable {
            struct Candidate: Decodable {
                var id: String?
                var accesskey: String?
                var song: String?
                var singer: String?
                var duration: Double?
            }
            var candidates: [Candidate]?
        }
        guard let resp = try? JSONDecoder().decode(Resp.self, from: data),
              let candidates = resp.candidates
        else { return [] }
        return candidates.prefix(5).compactMap { c in
            guard let id = c.id, let key = c.accesskey, let name = c.song, !name.isEmpty else { return nil }
            return LRCSearchHit(
                id: "kg-\(id)",
                provider: .kugou,
                trackName: name,
                artistName: c.singer ?? "",
                albumName: "",
                duration: (c.duration ?? 0) / 1000.0,
                syncedLyrics: nil,
                translationLyrics: nil,
                plainLyrics: nil,
                fetchMeta: "\(id)|\(key)")
        }
    }

    private static func fetchKugouLyrics(id: String, accesskey: String, title: String, artist: String) async -> LyricsDocument? {
        var components = URLComponents(string: "https://lyrics.kugou.com/download")
        components?.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "accesskey", value: accesskey),
            URLQueryItem(name: "fmt", value: "lrc"),
            URLQueryItem(name: "charset", value: "utf8"),
        ]
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        guard let (data, _) = await NetClient.fetch(req) else { return nil }
        struct Resp: Decodable { var content: String? }
        guard let resp = try? JSONDecoder().decode(Resp.self, from: data),
              let b64 = resp.content,
              let raw = Data(base64Encoded: b64),
              let text = String(data: raw, encoding: .utf8),
              !text.isEmpty
        else { return nil }
        return LyricsDocument.parseLRC(text, title: title, artist: artist, source: .online)
    }

    // MARK: - 源 3：LRCLIB（国际曲库补充）

    private struct LRCResponse: Decodable {
        var id: Int?
        var trackName: String?
        var artistName: String?
        var albumName: String?
        var duration: Double?
        var syncedLyrics: String?
        var plainLyrics: String?

        func toHit() -> LRCSearchHit? {
            guard let name = trackName, !name.isEmpty else { return nil }
            let synced = syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
            let plain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !(synced ?? "").isEmpty || !(plain ?? "").isEmpty else { return nil }
            return LRCSearchHit(
                id: "lr-\(id ?? Int.random(in: 1...999_999))",
                provider: .lrclib,
                trackName: name,
                artistName: artistName ?? "",
                albumName: albumName ?? "",
                duration: duration ?? 0,
                syncedLyrics: synced,
                translationLyrics: nil,
                plainLyrics: plain,
                fetchMeta: nil)
        }
    }

    private static func searchLRCLIB(query: String) async -> [LRCSearchHit] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("TwinTV/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = await NetClient.fetch(request),
              let list = try? JSONDecoder().decode([LRCResponse].self, from: data)
        else { return [] }
        return list.prefix(6).compactMap { $0.toHit() }
    }
}

/// YouTube TimedText（JSON3）解析与双语字幕拉取（原文 + 中文译文并行获取并时间对齐）。
enum YouTubeTimedText {
    private struct JSON3Payload: Decodable {
        struct Event: Decodable {
            struct Seg: Decodable { var utf8: String? }
            var tStartMs: Int?
            var dDurationMs: Int?
            var segs: [Seg]?
        }
        var events: [Event]?
    }

    static func parseJSON3(_ data: Data) -> [(from: Double, to: Double, text: String)] {
        guard let payload = try? JSONDecoder().decode(JSON3Payload.self, from: data),
              let events = payload.events
        else { return [] }
        var out: [(from: Double, to: Double, text: String)] = []
        out.reserveCapacity(events.count)
        for ev in events {
            guard let startMs = ev.tStartMs, let segs = ev.segs else { continue }
            let text = segs.compactMap(\.utf8)
                .joined()
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let from = Double(startMs) / 1000.0
            let dur = max(0.8, Double(ev.dDurationMs ?? 3000) / 1000.0)
            out.append((from, from + dur, text))
        }
        return out
    }

    static func fetchTrack(videoID: String, lang: String, translateTo: String? = nil) async -> SubtitleTrack? {
        guard !videoID.isEmpty, !lang.isEmpty else { return nil }
        var components = URLComponents(string: "https://www.youtube.com/api/timedtext")
        var items = [
            URLQueryItem(name: "v", value: videoID),
            URLQueryItem(name: "lang", value: lang),
            URLQueryItem(name: "fmt", value: "json3"),
        ]
        if let translateTo, !translateTo.isEmpty {
            items.append(URLQueryItem(name: "tlang", value: translateTo))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = await NetClient.fetch(request) else { return nil }
        let lines = parseJSON3(data)
        guard !lines.isEmpty else { return nil }
        return SubtitleTrack(name: translateTo ?? lang, language: translateTo ?? lang, lines: lines)
    }

    /// 获取 YouTube 双语字幕文档（原文轨 + 中文译文轨并行拉取并对齐）。
    static func fetchBilingual(
        videoID: String,
        primaryLang: String,
        nativeZhLang: String? = nil,
        targetLang: String = "zh-Hans"
    ) async -> LyricsDocument? {
        async let primaryTask = fetchTrack(videoID: videoID, lang: primaryLang)
        async let secondaryTask: SubtitleTrack? = {
            if let zh = nativeZhLang, !zh.isEmpty, zh != primaryLang {
                return await fetchTrack(videoID: videoID, lang: zh)
            }
            if !primaryLang.hasPrefix("zh") {
                return await fetchTrack(videoID: videoID, lang: primaryLang, translateTo: targetLang)
            }
            return nil
        }()
        guard let primary = await primaryTask else { return nil }
        let secondary = await secondaryTask
        return LyricsDocument.fromSubtitles(primary: primary, secondary: secondary)
    }
}
