import AVFoundation
import Foundation
import VideoToolbox

/// 一次播放的资源：把 playurl 的 DASH 流转成本机 HLS，并持有转发服务器。
///
/// owner 是 `PlayerModel`；换视频、换编码回退或关闭播放页时调用 `stop()`。
final class PlaybackSession: Sendable {
    enum Codec: Int, Sendable {
        case avc = 7
        case hevc = 12
        case av1 = 13
    }

    enum SessionError: LocalizedError {
        case noPlayableStream
        case flvOnly

        var errorDescription: String? {
            switch self {
            case .noPlayableStream: "没有可播放的视频流"
            case .flvOnly: "这个视频只有 FLV 格式，暂不支持"
            }
        }
    }

    let server: LoopbackServer
    let masterURL: URL
    let codec: Codec?
    /// 实际放进播放列表的清晰度 ID，从高到低。
    let qualities: [Int]
    /// 播放列表里是否有 HDR 档。
    let hasHDR: Bool

    /// HDR 与杜比视界档：只有一档、选中后弱网降不下来，先不放进阶梯（后续按屏幕能力单独加入）。
    static let hdrQualityIDs: Set<Int> = [125, 126, 129]

    private init(server: LoopbackServer, masterURL: URL, codec: Codec?, qualities: [Int], hasHDR: Bool = false) {
        self.hasHDR = hasHDR
        self.server = server
        self.masterURL = masterURL
        self.codec = codec
        self.qualities = qualities
    }

    func stop() { server.stop() }

    /// CDN 需要的请求头：浏览器 UA 与视频页 Referer（实测缺一即 403）。
    static func cdnHeaders(referer: String) -> [String: String] {
        [
            "User-Agent":
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            "Referer": referer,
        ]
    }

    /// 音质：标准（AAC）、Hi-Res 无损（FLAC）、杜比全景声（E-AC-3 JOC）。后两者只有稿件提供时才可选。
    enum AudioChoice: String, CaseIterable, Sendable {
        case standard, hiRes, dolby
        var title: String {
            switch self {
            case .standard: "标准音质"
            case .hiRes: "Hi-Res 无损"
            case .dolby: "杜比全景声"
            }
        }
    }

    /// 用户选择的清晰度与音质。`quality` 为 nil 时所有清晰度放进阶梯，由 AVPlayer 按网速自适应。
    struct StreamOptions: Sendable, Equatable {
        var quality: Int?
        var audio: AudioChoice = .standard
        /// 仅音频（“播放音频”）：只取音频流，不下载画面。
        var audioOnly = false
    }

    /// 设置键：视频编码偏好，"auto" / "av1" / "hevc" / "avc"（对应 wiliwili 的“视频编码”设置）。
    static let codecPreferenceKey = "videoCodec"

    /// 自动选择性能最好的编码：按“硬件能解 → 码率最低”排序，且该编码要覆盖 AVC 的全部清晰度（不缺档）。
    /// - AV1：同画质码率最低（约为 AVC 的一半）；只在本机有 AV1 硬解（M3 及以后）时选用，软解太耗电；
    /// - HEVC：码率约为 AVC 的六成，Apple 芯片全部硬解；
    /// - AVC：兼容性兜底。
    /// 用户在设置里指定编码时优先用指定的（没有该编码的流则按自动规则）。`excluding` 用于起播失败后的逐级回退。
    static func chooseCodec(_ videos: [DashStream], excluding: Set<Codec> = []) -> Codec? {
        let sdr = videos.filter { !hdrQualityIDs.contains($0.id) }
        func ids(_ c: Codec) -> Set<Int> { Set(sdr.filter { $0.codecid == c.rawValue }.map(\.id)) }
        let avc = ids(.avc)
        func usable(_ c: Codec) -> Bool {
            !excluding.contains(c) && !ids(c).isEmpty && (c == .avc || ids(c).isSuperset(of: avc))
                && hardwareDecodes(c)
        }
        let preference = UserDefaults.standard.string(forKey: codecPreferenceKey) ?? "auto"
        let forced: Codec? = switch preference {
        case "av1": .av1
        case "hevc": .hevc
        case "avc": .avc
        default: nil
        }
        if let forced, usable(forced) { return forced }
        // 自动：画质优先——在本机能硬解的编码里，先比最高清晰度档位，同档按等效画质码率排序
        // （HEVC 约 1.5×、AV1 约 1.8× 编码效率，避免同 1080P 下误选压缩感更重的 AVC）。
        let candidates = [Codec.hevc, .av1, .avc].filter { !excluding.contains($0) && !ids($0).isEmpty && hardwareDecodes($0) }
        func efficiencyMultiplier(_ c: Codec) -> Double {
            switch c {
            case .av1: 1.8
            case .hevc: 1.5
            case .avc: 1.0
            }
        }
        func score(_ c: Codec) -> (Int, Int) {
            let streams = sdr.filter { $0.codecid == c.rawValue }
            let top = streams.map(\.id).max() ?? 0
            let rawBW = streams.filter { $0.id == top }.map(\.bandwidth).max() ?? 0
            let effectiveBW = Int(Double(rawBW) * efficiencyMultiplier(c))
            return (top, effectiveBW)
        }
        if let best = candidates.max(by: { score($0) < score($1) }) { return best }
        // 都不满足“覆盖全部档位”时，退而求其次：有哪个用哪个。
        for c in [Codec.hevc, .avc, .av1] where !excluding.contains(c) && !ids(c).isEmpty { return c }
        return nil
    }

    static func hardwareDecodes(_ codec: Codec) -> Bool {
        switch codec {
        case .avc: true
        case .hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .av1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        }
    }

    static func make(
        referer: String, playURL: PlayURL, startTime: Double?, excluding: Set<Codec> = [],
        subtitles: [SubtitleTrack] = [], allowHDR: Bool = false, options: StreamOptions = .init()
    ) async throws -> PlaybackSession {
        let headers = cdnHeaders(referer: referer)

        // 老视频：只有整段 MP4（durl），直接经转发服务器播放；FLV 不支持。
        guard let dash = playURL.dash, !dash.video.isEmpty else {
            guard let first = playURL.durl.first, playURL.durl.count == 1 else {
                throw playURL.durl.isEmpty ? SessionError.noPlayableStream : SessionError.flvOnly
            }
            let urls = CDNPolicy.vodURLs([first.url] + first.backupURL)
            if urls.first?.path.hasSuffix(".flv") == true { throw SessionError.flvOnly }
            let server = LoopbackServer(playlists: [:], tracks: ["/t/0": urls], upstreamHeaders: headers)
            let port = try await server.start()
            return PlaybackSession(
                server: server, masterURL: URL(string: "http://127.0.0.1:\(port)/t/0")!, codec: nil,
                qualities: [playURL.quality])
        }

        guard var codec = chooseCodec(dash.video, excluding: excluding) else { throw SessionError.noPlayableStream }
        // 选了 HDR / 杜比视界档：HDR 流都是 HEVC，SDR 阶梯也换成 HEVC 才能和 HDR 档放在同一个播放列表里。
        let wantsHDR = options.quality.map { hdrQualityIDs.contains($0) } ?? false
        // 自动清晰度时也一样（参考 BiliPai：自动选设备支持的最高档，含 HDR / 杜比视界）；设置里指定了编码则尊重指定。
        let codecForced = (UserDefaults.standard.string(forKey: codecPreferenceKey) ?? "auto") != "auto"
        let autoHDR = options.quality == nil && !codecForced && dash.video.contains { hdrQualityIDs.contains($0.id) }
        if wantsHDR || autoHDR, allowHDR, !excluding.contains(.hevc),
            dash.video.contains(where: { $0.codecid == Codec.hevc.rawValue && !hdrQualityIDs.contains($0.id) })
        {
            codec = .hevc
        }
        // 按清晰度从高到低、同清晰度按码率从高到低排序。
        var videoStreams = dash.video
            .filter { $0.codecid == codec.rawValue && !hdrQualityIDs.contains($0.id) }
            .sorted { a, b in
                if a.id != b.id { return a.id > b.id }
                return a.bandwidth > b.bandwidth
            }
        // 指定了清晰度（非 HDR 档）时只放这一档；该编码没有这一档时保留全部。
        if let q = options.quality, !hdrQualityIDs.contains(q) {
            let fixed = videoStreams.filter { $0.id == q }
            if !fixed.isEmpty { videoStreams = fixed }
        } else if options.quality == nil {
            // 自动清晰度：仅保留最高 2 个清晰度档位（每档取最高码率流），
            // 防止 AVPlayer HLS ABR 在窗口尺寸较小或短暂波动时降级到模糊的 480P / 360P。
            var seenIDs: [Int] = []
            var kept: [DashStream] = []
            for stream in videoStreams {
                if !seenIDs.contains(stream.id) {
                    if seenIDs.count >= 2 { break }
                    seenIDs.append(stream.id)
                    kept.append(stream)
                }
            }
            if !kept.isEmpty { videoStreams = kept }
        }
        if options.audioOnly { videoStreams = [] }
        // 音频：默认码率最高的 AAC；选了 Hi-Res / 杜比全景声且稿件提供时换成对应的流。
        let aac = dash.audio.max { $0.bandwidth < $1.bandwidth }
        let audioStream: DashStream? = switch options.audio {
        case .standard: aac
        case .hiRes: dash.flac ?? aac
        case .dolby: dash.dolby.max { $0.bandwidth < $1.bandwidth } ?? aac
        }

        let all = videoStreams + (audioStream.map { [$0] } ?? [])
        // HDR 探测（SIDX + 初始化段）与 SDR 分段索引并行发起，省掉 2 次串行网络往返。
        async let hdrCandidate: IndexedTrack? = (allowHDR && codec == .hevc && !options.audioOnly)
            ? loadHDR(dash.video, headers: headers, preferred: wantsHDR ? options.quality : nil)
            : nil
        let indexed = try await withThrowingTaskGroup(of: (Int, IndexedTrack?).self) { group in
            for (i, stream) in all.enumerated() {
                group.addTask { (i, await Self.loadIndex(stream, headers: headers)) }
            }
            var result = [IndexedTrack?](repeating: nil, count: all.count)
            for try await (i, track) in group { result[i] = track }
            return result
        }

        var playlists: [String: String] = [:]
        var tracks: [String: [URL]] = [:]
        var videos: [(IndexedTrack, String)] = []
        for (i, track) in indexed.enumerated() {
            guard let track else { continue }
            let mediaPath = "/t/\(i)"
            tracks[mediaPath] = CDNPolicy.vodURLs(track.stream.allURLs)
            let playlistPath = "/p/\(i).m3u8"
            playlists[playlistPath] = HLSBuilder.mediaPlaylist(track: track, uri: mediaPath)
            if i < videoStreams.count { videos.append((track, playlistPath)) }
        }
        // 仅音频：主列表只有一个音频变体（不下载任何画面）。
        if options.audioOnly, let track = indexed.last ?? nil, audioStream != nil {
            let path = "/p/\(all.count - 1).m3u8"
            let codecs = track.stream.codecs.isEmpty ? "mp4a.40.2" : track.stream.codecs
            var lines = ["#EXTM3U", "#EXT-X-VERSION:7"]
            if let startTime, startTime > 0 {
                lines.append(String(format: "#EXT-X-START:TIME-OFFSET=%.3f,PRECISE=YES", startTime))
            }
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(max(track.index.peakBitRate, 64000)),CODECS=\"\(codecs)\"")
            lines.append(path)
            playlists["/master.m3u8"] = lines.joined(separator: "\n") + "\n"
            let server = LoopbackServer(playlists: playlists, tracks: tracks, upstreamHeaders: headers)
            let port = try await server.start()
            return PlaybackSession(
                server: server, masterURL: URL(string: "http://127.0.0.1:\(port)/master.m3u8")!, codec: nil,
                qualities: [], hasHDR: false)
        }
        guard !videos.isEmpty else { throw SessionError.noPlayableStream }

        // HDR：只在 HEVC 阶梯上加一档（HDR 流都是 HEVC），按 杜比视界 126 → HDR Vivid 129 → HDR 真彩 125 取第一个可用的。
        // 选中 HDR 后 AVPlayer 不会在弱网时降回 SDR，所以只在调用方确认屏幕与设置都允许时才加。
        var taps: [String: @Sendable (Data) -> Void] = [:]
        var hdrSource = ""
        if let hdr = await hdrCandidate,
            abs(hdr.index.earliestPresentationTime - videos[0].0.index.earliestPresentationTime) < 0.01
        {
            let i = all.count
            // 逐帧动态元数据：杜比视界读 RPU，HDR Vivid（129）读 CUVA SEI；HDR10（125）只有静态元数据，交给 GPU 测光。
            if hdr.dynamicRange?.isDolbyVision == true || hdr.stream.id == 129 {
                let store = DolbyVisionMetadataStore.shared
                taps["/t/\(i)"] = { store.ingest($0) }
                hdrSource = hdr.dynamicRange?.isDolbyVision == true ? "杜比视界动态元数据" : "HDR Vivid 动态元数据"
            }
            tracks["/t/\(i)"] = CDNPolicy.vodURLs(hdr.stream.allURLs)
            playlists["/p/\(i).m3u8"] = HLSBuilder.mediaPlaylist(track: hdr, uri: "/t/\(i)")
            videos.insert((hdr, "/p/\(i).m3u8"), at: 0)
        }
        var audio: (IndexedTrack, String)?
        if audioStream != nil, let track = indexed.last ?? nil {
            audio = (track, "/p/\(all.count - 1).m3u8")
        }
        // 字幕轨：每条字幕一份 vtt 与一个单分段媒体列表。
        let mediaStart = videos.first?.0.index.earliestPresentationTime ?? 0
        let totalDuration = videos.first?.0.index.totalDuration ?? Double(playURL.timelength) / 1000
        var subtitleEntries: [(name: String, language: String, uri: String)] = []
        var dynamic: [String: @Sendable () async -> String] = [:]
        for (i, sub) in subtitles.enumerated() {
            if let pending = sub.translation {
                // 翻译轨：30 秒一段，请求到哪段才翻哪段。
                let count = pending.job.segmentCount
                playlists["/s/\(i).m3u8"] = WebVTT.segmentedPlaylist(
                    count: count, segment: SubtitleTranslationJob.segmentDuration, duration: totalDuration,
                    uri: { "/s/\(i)/\($0).vtt" })
                let n = max(count, Int((totalDuration / SubtitleTranslationJob.segmentDuration).rounded(.up)))
                for k in 0..<n {
                    dynamic["/s/\(i)/\(k).vtt"] = {
                        await pending.job.vtt(segment: k, bilingual: pending.bilingual, mediaStart: mediaStart)
                    }
                }
            } else {
                playlists["/s/\(i).vtt"] = WebVTT.encode(sub, mediaStart: mediaStart)
                playlists["/s/\(i).m3u8"] = WebVTT.playlist(duration: totalDuration, uri: "/s/\(i).vtt")
            }
            subtitleEntries.append((sub.name, sub.language, "/s/\(i).m3u8"))
        }
        playlists["/master.m3u8"] = HLSBuilder.masterPlaylist(
            videos: videos, audio: audio, startTime: startTime, subtitles: subtitleEntries)

        DolbyVisionMetadataStore.shared.reset()
        DolbyVisionMetadataStore.shared.prepare(source: hdrSource)
        let server = LoopbackServer(playlists: playlists, tracks: tracks, upstreamHeaders: headers, taps: taps, dynamic: dynamic)
        let port = try await server.start()
        let qualities = Array(Set(videos.map { $0.0.stream.id })).sorted(by: >)
        return PlaybackSession(
            server: server, masterURL: URL(string: "http://127.0.0.1:\(port)/master.m3u8")!, codec: codec,
            qualities: qualities, hasHDR: videos.contains { $0.0.dynamicRange != nil })
    }

    /// 取一档 HDR 流：并行读 SIDX 与初始化段，判定 PQ/HLG（及杜比视界补充编码）。
    private static func loadHDR(
        _ streams: [DashStream], headers: [String: String], preferred: Int? = nil
    ) async -> IndexedTrack? {
        // 杜比视界档只在本机能播杜比视界时用（参考 BiliPai：画质按解码与显示能力过滤），否则改用 HDR 真彩 / HDR Vivid。
        let dolbyVision = AVURLAsset.isPlayableExtendedMIMEType("video/mp4; codecs=\"dvh1.08.06\"")
        // 自动顺序：杜比视界 → HDR Vivid（HDR10 + 逐帧动态元数据）→ HDR 真彩（只有静态元数据）。
        let order = ((preferred.map { [$0] } ?? []) + [126, 129, 125].filter { $0 != preferred })
            .filter { $0 != 126 || dolbyVision }
        for id in order {
            guard let stream = streams.first(where: { $0.id == id }), let initRange = stream.initialization else { continue }
            async let trackTask = loadIndex(stream, headers: headers)
            async let rangeTask = detectDynamicRange(stream: stream, initRange: initRange, headers: headers)
            guard var track = await trackTask, let range = await rangeTask else { continue }
            track.dynamicRange = range
            return track
        }
        return nil
    }

    private static func detectDynamicRange(
        stream: DashStream, initRange: ClosedRange<Int>, headers: [String: String]
    ) async -> DynamicRange? {
        for url in CDNPolicy.vodURLs(stream.allURLs) {
            var request = URLRequest(url: url)
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            request.setValue("bytes=\(initRange.lowerBound)-\(initRange.upperBound)", forHTTPHeaderField: "Range")
            if let (data, _) = await NetClient.fetch(request, on: NetClient.media),
                let range = DynamicRange.detect(initSegment: data)
            {
                return range
            }
        }
        return nil
    }

    /// 读取一路流的 SIDX。失败返回 nil（这一路不放进播放列表），依次尝试主地址与备用地址。
    private static func loadIndex(_ stream: DashStream, headers: [String: String]) async -> IndexedTrack? {
        guard let indexRange = stream.indexRange, let initialization = stream.initialization else { return nil }
        for url in CDNPolicy.vodURLs(stream.allURLs) {
            var request = URLRequest(url: url)
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            request.setValue("bytes=\(indexRange.lowerBound)-\(indexRange.upperBound)", forHTTPHeaderField: "Range")
            request.timeoutInterval = 8
            guard let (data, http) = await NetClient.fetch(request, on: NetClient.media),
                http.statusCode == 206 || http.statusCode == 200
            else { continue }
            // 服务端忽略 Range 返回整个文件时，取出 index_range 那一段。
            let slice = http.statusCode == 200 && data.count > indexRange.upperBound
                ? data.subdata(in: indexRange.lowerBound..<(indexRange.upperBound + 1)) : data
            if let index = try? SegmentIndex.parse(slice, boxStart: indexRange.lowerBound), !index.segments.isEmpty {
                return IndexedTrack(stream: stream, index: index, initialization: initialization)
            }
        }
        return nil
    }
}
