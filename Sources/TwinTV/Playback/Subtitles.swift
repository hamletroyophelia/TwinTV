import Foundation

// CC 字幕，移植自 wiliwili `get_page_detail` 与 `SubtitleData`：
// `/x/player/wbi/v2` 给出字幕列表（含 AI 字幕），每条字幕是一个 JSON：body[{from, to, content}]。
// 原生版把它们转成 WebVTT，作为 HLS 的字幕轨交给 AVPlayer，出现在系统播放器的字幕菜单里。

struct SubtitleTrack: Sendable {
    let name: String
    let language: String
    let lines: [(from: Double, to: Double, text: String)]
    /// 系统翻译轨：内容按段在播放时生成（见 SubtitleTranslationJob）。
    var translation: PendingTranslation? = nil

    struct PendingTranslation: Sendable {
        let job: SubtitleTranslationJob
        let bilingual: Bool
    }
}

/// `/x/player/wbi/v2` 的数据：字幕列表与上次观看位置。
struct PlayerPage: Decodable, Sendable {
    struct Sub: Decodable, Sendable {
        var lan = ""
        var lanDoc = ""
        var url = ""
        enum CodingKeys: String, CodingKey { case lan, lan_doc, subtitle_url }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lan = c.string(.lan)
            lanDoc = c.string(.lan_doc)
            url = c.string(.subtitle_url)
        }
    }

    var subtitles: [Sub] = []
    /// 毫秒。
    var lastPlayTime = 0
    var lastPlayCid: UInt64 = 0
    /// 视频分段（UP 主设置的章节）。
    var viewPoints: [Chapter] = []

    struct Chapter: Decodable, Sendable, Hashable {
        var from = 0.0
        var to = 0.0
        var title = ""
        enum CodingKeys: String, CodingKey { case from, to, content }
        init(from: Double, to: Double, title: String) {
            self.from = from
            self.to = to
            self.title = title
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            from = Double(c.int(.from))
            to = Double(c.int(.to))
            title = c.string(.content)
        }
    }

    enum CodingKeys: String, CodingKey { case subtitle, last_play_time, last_play_cid, view_points }
    enum Inner: String, CodingKey { case subtitles }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.nestedContainer(keyedBy: Inner.self, forKey: .subtitle) { subtitles = s.list(.subtitles) }
        lastPlayTime = c.int(.last_play_time)
        lastPlayCid = c.uint64(.last_play_cid)
        viewPoints = c.list(.view_points)
    }
}

extension BiliAPI {
    static let pageDetail = apiBase + "/x/player/wbi/v2"

    /// 播放器信息（`/x/player/wbi/v2`）：CC 字幕与登录后的上次观看位置（断点续播）。
    struct PlayerInfo: Sendable {
        var subtitles: [SubtitleTrack] = []
        /// 上次在这个分 P 看到的秒数；没有记录或不是同一分 P 时为 nil。
        var lastPlayTime: Double?
        var chapters: [PlayerPage.Chapter] = []
    }

    static func getPlayerInfo(bvid: String, cid: UInt64) async -> PlayerInfo {
        guard let page = await fetchPlayerPage(bvid: bvid, cid: cid) else { return PlayerInfo() }
        let resume = page.lastPlayCid == cid && page.lastPlayTime > 5000 ? Double(page.lastPlayTime) / 1000 : nil
        let tracks = await SubtitleTranslator.addTranslations(to: await downloadSubtitles(page.subtitles))
        return PlayerInfo(subtitles: tracks, lastPlayTime: resume, chapters: page.viewPoints)
    }

    /// 某个分 P 的字幕列表并下载全部字幕。失败或没有字幕时返回空数组（不影响播放）。
    static func getSubtitles(bvid: String, cid: UInt64) async -> [SubtitleTrack] {
        await getPlayerInfo(bvid: bvid, cid: cid).subtitles
    }

    private static func fetchPlayerPage(bvid: String, cid: UInt64) async -> PlayerPage? {
        guard !bvid.isEmpty else { return nil }
        return try? await BiliHTTP.shared.getResultWithWbi(pageDetail, [("bvid", bvid), ("cid", String(cid))])
    }

    private static func downloadSubtitles(_ subtitles: [PlayerPage.Sub]) async -> [SubtitleTrack] {
        struct Body: Decodable {
            struct Line: Decodable { var from: Double; var to: Double; var content: String }
            var body: [Line]
        }
        return await withTaskGroup(of: (Int, SubtitleTrack?).self) { group in
            for (i, sub) in subtitles.enumerated() {
                group.addTask {
                    var raw = sub.url
                    if raw.hasPrefix("//") { raw = "https:" + raw }
                    guard let url = URL(string: raw), let data = await NetClient.data(url),
                        let body = try? JSONDecoder().decode(Body.self, from: data)
                    else { return (i, nil) }
                    // ai-zh → zh，供系统按语言偏好选择。
                    let lang = sub.lan.replacingOccurrences(of: "ai-", with: "")
                    return (i, SubtitleTrack(
                        name: sub.lanDoc.isEmpty ? sub.lan : sub.lanDoc, language: lang,
                        lines: body.body.map { ($0.from, $0.to, $0.content) }))
                }
            }
            var result = [SubtitleTrack?](repeating: nil, count: subtitles.count)
            for await (i, t) in group { result[i] = t }
            return result.compactMap { $0 }
        }
    }
}

enum WebVTT {
    /// 生成 WebVTT。`X-TIMESTAMP-MAP` 把字幕的 0 秒对齐到视频第一个分段的媒体时间（90 kHz 时钟），
    /// 视频不从 0 开始时字幕也不会错位。
    static func encode(_ track: SubtitleTrack, mediaStart: Double) -> String {
        var out = ["WEBVTT", "X-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:\(Int(mediaStart * 90000))", ""]
        for (i, line) in track.lines.enumerated() {
            out.append(String(i + 1))
            out.append("\(stamp(line.from)) --> \(stamp(line.to))")
            out.append(line.text.replacingOccurrences(of: "-->", with: "->"))
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// 按固定时长分段的字幕媒体列表（翻译轨用：播放器只请求当前附近的分段）。
    static func segmentedPlaylist(count: Int, segment: Double, duration: Double, uri: (Int) -> String) -> String {
        var lines = [
            "#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(Int(segment.rounded(.up)))",
            "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0",
        ]
        let total = max(duration, Double(count) * segment)
        let n = max(1, Int((total / segment).rounded(.up)))
        for i in 0..<n {
            lines.append(String(format: "#EXTINF:%.3f,", min(segment, total - Double(i) * segment)))
            lines.append(uri(i))
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// 只有一个分段（整份 vtt）的字幕媒体列表。
    static func playlist(duration: Double, uri: String) -> String {
        let d = max(duration, 1)
        return [
            "#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:\(Int(d.rounded(.up)))", "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0", String(format: "#EXTINF:%.3f,", d), uri, "#EXT-X-ENDLIST", "",
        ].joined(separator: "\n")
    }

    private static func stamp(_ t: Double) -> String {
        let ms = Int((t * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
