import Foundation

/// 一路已建好索引的 DASH 流：上游地址、初始化段范围与分段列表。
struct IndexedTrack: Sendable {
    let stream: DashStream
    let index: SegmentIndex
    let initialization: ClosedRange<Int>
    /// 只有 HDR 档有值。
    var dynamicRange: DynamicRange? = nil
}

/// 生成 HLS 播放列表（fMP4 + 字节范围），让 AVPlayer 播放 B 站的 DASH 流。
///
/// 每路流是一个媒体列表：`EXT-X-MAP` 指向初始化段，每个分段用 `EXT-X-BYTERANGE` 指向原文件中的一段。
/// 所有分段 URI 都是本机转发服务器上的同一个路径 `/t/<序号>`，AVPlayer 会按 BYTERANGE 发 Range 请求，
/// 服务器原样转给 CDN。
enum HLSBuilder {
    static func mediaPlaylist(track: IndexedTrack, uri: String) -> String {
        let target = Int((track.index.segments.map(\.duration).max() ?? 1).rounded(.up))
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(max(target, 1))",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MAP:URI=\"\(uri)\",BYTERANGE=\"\(track.initialization.count)@\(track.initialization.lowerBound)\"",
        ]
        lines.reserveCapacity(lines.count + track.index.segments.count * 3 + 1)
        for seg in track.index.segments {
            lines.append(String(format: "#EXTINF:%.5f,", seg.duration))
            lines.append("#EXT-X-BYTERANGE:\(seg.size)@\(seg.offset)")
            lines.append(uri)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// master 列表：每路视频一个 variant，共用一个音频组。
    /// - Parameters:
    ///   - videos: (轨道, 媒体列表 URI)
    ///   - audio: 音频轨道与媒体列表 URI；没有声音的稿件为 nil。
    ///   - startTime: 起播位置（秒），写进 `EXT-X-START`，item 就绪时就在这里，不需要再 seek。
    static func masterPlaylist(
        videos: [(IndexedTrack, String)], audio: (IndexedTrack, String)?, startTime: Double?,
        subtitles: [(name: String, language: String, uri: String)] = []
    ) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        if let startTime, startTime > 0 {
            lines.append(String(format: "#EXT-X-START:TIME-OFFSET=%.3f,PRECISE=YES", startTime))
        }
        if let (track, uri) = audio {
            _ = track
            lines.append(
                "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"原声\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(uri)\"")
        }
        // 字幕组：系统播放器的字幕菜单里列出这些语言，默认不显示（AUTOSELECT=YES 允许按系统偏好自动选中）。
        for sub in subtitles {
            lines.append(
                "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\(sub.name)\",LANGUAGE=\"\(sub.language)\","
                    + "DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI=\"\(sub.uri)\"")
        }
        let audioPeak = audio?.0.index.peakBitRate ?? 0
        let audioAvg = audio?.0.index.averageBitRate ?? 0
        let audioCodec = audio.map { $0.0.stream.codecs.isEmpty ? "mp4a.40.2" : $0.0.stream.codecs }

        for (track, uri) in videos {
            let s = track.stream
            var attrs = [
                "BANDWIDTH=\(track.index.peakBitRate + audioPeak)",
                "AVERAGE-BANDWIDTH=\(track.index.averageBitRate + audioAvg)",
                "CODECS=\"\([track.dynamicRange?.codecsOverride ?? s.codecs, audioCodec].compactMap { $0 }.joined(separator: ","))\"",
            ]
            if s.width > 0, s.height > 0 { attrs.append("RESOLUTION=\(s.width)x\(s.height)") }
            if let fps = Double(s.frameRate), fps > 0 { attrs.append(String(format: "FRAME-RATE=%.3f", fps)) }
            // 只要有一档写了 VIDEO-RANGE，其余档都要写（HLS 规范），SDR 档写 SDR。
            if videos.contains(where: { $0.0.dynamicRange != nil }) {
                attrs.append("VIDEO-RANGE=\(track.dynamicRange?.range ?? "SDR")")
                if let supplemental = track.dynamicRange?.supplementalCodecs {
                    attrs.append("SUPPLEMENTAL-CODECS=\"\(supplemental)\"")
                }
            }
            if audio != nil { attrs.append("AUDIO=\"aud\"") }
            if !subtitles.isEmpty { attrs.append("SUBTITLES=\"subs\"") }
            lines.append("#EXT-X-STREAM-INF:" + attrs.joined(separator: ","))
            lines.append(uri)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
