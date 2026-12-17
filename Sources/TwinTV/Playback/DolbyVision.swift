import Foundation
import os

/// 一帧（一个镜头）的 HDR 亮度元数据，PQ 编码值 0…1。
///
/// 来源：杜比视界 RPU 的 L1（镜头最暗 / 平均 / 最亮）与 L2（调色师为某个目标屏幕峰值做的修饰）；
/// 没有杜比视界时由 GPU 逐帧测光得到（只有 min/avg/max）。
struct HDRSceneMetadata: Sendable, Equatable {
    var minPQ: Float
    var avgPQ: Float
    var maxPQ: Float
    var trims: [DolbyVisionTrim] = []
    var sceneCut = false
}

/// 杜比视界 L2 修饰（SMPTE ST 2094-10 的 Trim Pass）：对映射到 `targetMaxPQ` 屏幕后的结果做 slope / offset / power，
/// 并调整饱和度。12 位码值，2048 为中性。
struct DolbyVisionTrim: Sendable, Equatable {
    var targetMaxPQ: Float
    var slope: Float
    var offset: Float
    var power: Float
    var chromaWeight: Float
    var saturationGain: Float
}

/// 杜比视界 RPU（HEVC NAL 类型 62）解析，只取显示管理元数据。
///
/// 语法按 ETSI GS CCM 001 / FFmpeg `dovi_rpudec.c` 与 dovi_tool：rpu_data_header → rpu_data_mapping（跳过）
/// → vdr_dm_data_payload → 扩展块（L1、L2）。双层流（profile 7，带 NLQ）不解析。
enum DolbyVisionRPU {
    /// `nal` 是去掉起始码 / 长度前缀后的整个 NAL（含 2 字节 NAL 头）。
    static func parse(nal: UnsafeBufferPointer<UInt8>) -> HDRSceneMetadata? {
        guard nal.count > 8, (nal[0] >> 1) & 0x3F == 62 else { return nil }
        // 去掉防竞争字节（00 00 03 → 00 00）。
        var bytes: [UInt8] = []
        bytes.reserveCapacity(nal.count)
        var zeros = 0
        for i in 2..<nal.count {
            let b = nal[i]
            if zeros >= 2, b == 3 {
                zeros = 0
                continue
            }
            zeros = b == 0 ? zeros + 1 : 0
            bytes.append(b)
        }
        guard bytes.first == 0x19 else { return nil }
        // 映射段里多项式一阶时是否带 linear_interp_flag 各实现说法不一：两种都试，取扩展块长度对得上的那个。
        for linearFlag in [false, true] {
            var r = BitReader(bytes, start: 1)
            if let meta = try? parsePayload(&r, linearInterpFlag: linearFlag) { return meta }
        }
        return nil
    }

    private struct Invalid: Error {}

    private static func parsePayload(_ r: inout BitReader, linearInterpFlag: Bool) throws -> HDRSceneMetadata? {
        let rpuType = try r.bits(6)
        guard rpuType == 2 else { throw Invalid() }
        let rpuFormat = try r.bits(11)
        _ = try r.bits(4)  // vdr_rpu_profile
        _ = try r.bits(4)  // vdr_rpu_level
        guard try r.bit() else { throw Invalid() }  // vdr_seq_info_present_flag（单独解析每个 RPU，必须有）
        _ = try r.bit()  // chroma_resampling_explicit_filter_flag
        let coefType = try r.bits(2)
        var coefDenom = 32
        if coefType == 0 {
            coefDenom = Int(try r.ue())
            guard (13...32).contains(coefDenom) else { throw Invalid() }
        } else if coefType != 1 {
            throw Invalid()
        }
        _ = try r.bits(2)  // vdr_rpu_normalized_idc
        _ = try r.bit()  // bl_video_full_range_flag
        var blBitDepth = 10
        var disableResidual = true
        if rpuFormat & 0x700 == 0 {
            blBitDepth = Int(try r.ue()) + 8
            _ = try r.ue()  // el_bit_depth_minus8（高位可能含 ext_mapping_idc）
            _ = try r.ue()  // vdr_bit_depth_minus8
            _ = try r.bit()  // spatial_resampling_filter_flag
            _ = try r.bits(3)
            _ = try r.bit()  // el_spatial_resampling_filter_flag
            disableResidual = try r.bit()
        }
        guard (8...16).contains(blBitDepth) else { throw Invalid() }
        let dmPresent = try r.bit()
        let usePrev = try r.bit()
        // 带残差层（NLQ）的双层流不处理。
        if rpuFormat & 0x700 == 0, !disableResidual { return nil }

        func coef(signed: Bool) throws {
            if coefType == 0 {
                _ = signed ? try r.se() : Int64(try r.ue())
                _ = try r.bits(coefDenom)
            } else {
                _ = try r.bits(32)
            }
        }

        if usePrev {
            _ = try r.ue()  // prev_vdr_rpu_id
        } else {
            _ = try r.ue()  // vdr_rpu_id
            _ = try r.ue()  // mapping_color_space
            _ = try r.ue()  // mapping_chroma_format_idc
            var pivots = [Int](repeating: 0, count: 3)
            for c in 0..<3 {
                let n = Int(try r.ue()) + 2
                guard n <= 9 else { throw Invalid() }
                pivots[c] = n
                for _ in 0..<n { _ = try r.bits(blBitDepth) }
            }
            let xParts = try r.ue()
            let yParts = try r.ue()
            guard xParts == 0, yParts == 0 else { throw Invalid() }
            for c in 0..<3 {
                for _ in 0..<(pivots[c] - 1) {
                    switch try r.ue() {
                    case 0:  // 多项式
                        let orderMinus1 = Int(try r.ue())
                        guard orderMinus1 <= 1 else { throw Invalid() }
                        if linearInterpFlag, orderMinus1 == 0, try r.bit() {
                            throw Invalid()  // 线性插值形式：实际片源没有见过，按不支持处理
                        }
                        for _ in 0...(orderMinus1 + 1) { try coef(signed: true) }
                    case 1:  // MMR
                        let order = Int(try r.bits(2)) + 1  // mmr_order_minus1
                        guard (1...3).contains(order) else { throw Invalid() }
                        try coef(signed: true)
                        for _ in 0..<(order * 7) { try coef(signed: true) }
                    default:
                        throw Invalid()
                    }
                }
            }
        }
        guard dmPresent else { return nil }

        _ = try r.ue()  // affected_dm_metadata_id
        _ = try r.ue()  // current_dm_metadata_id
        let sceneRefresh = try r.ue() != 0
        _ = try r.bits(16 * 9)  // ycc_to_rgb 系数
        _ = try r.bits(32 * 3)  // ycc_to_rgb 偏移
        _ = try r.bits(16 * 9)  // rgb_to_lms 系数
        let eotf = try r.bits(16)
        _ = try r.bits(16 + 16 + 32)  // signal_eotf_param0…2
        let bitDepth = try r.bits(5)
        _ = try r.bits(2 + 2 + 2)  // 色彩空间、色度格式、full range
        let sourceMin = try r.bits(12)
        let sourceMax = try r.bits(12)
        _ = try r.bits(10)  // source_diagonal
        guard eotf == 65535 || eotf == 0, (8...16).contains(bitDepth), sourceMin <= sourceMax else { throw Invalid() }

        var meta: HDRSceneMetadata?
        var trims: [DolbyVisionTrim] = []
        let blocks = Int(try r.ue())
        guard blocks <= 32 else { throw Invalid() }
        if blocks > 0 { r.align() }
        for _ in 0..<blocks {
            let length = Int(try r.ue())
            let level = try r.bits(8)
            let start = r.position
            switch level {
            case 1:
                guard length == 5 else { throw Invalid() }
                let lo = Float(try r.bits(12)), maxV = Float(try r.bits(12)), avg = Float(try r.bits(12))
                guard lo <= avg, avg <= maxV else { throw Invalid() }
                meta = HDRSceneMetadata(minPQ: lo / 4095, avgPQ: avg / 4095, maxPQ: maxV / 4095)
            case 2:
                guard length == 11 else { throw Invalid() }
                let target = Float(try r.bits(12))
                let v = try (0..<5).map { _ in Float(try r.bits(12)) / 4096 }
                trims.append(
                    DolbyVisionTrim(
                        targetMaxPQ: target / 4095, slope: v[0] + 0.5, offset: v[1] - 0.5, power: v[2] + 0.5,
                        chromaWeight: v[3] - 0.5, saturationGain: v[4] + 0.5))
            case 4: guard length == 3 else { throw Invalid() }
            case 5: guard length == 7 else { throw Invalid() }
            case 6: guard length == 8 else { throw Invalid() }
            default: break
            }
            let used = r.position - start
            guard used <= length * 8 else { throw Invalid() }
            try r.skip(length * 8 - used)
        }
        guard var meta else { throw Invalid() }
        // 镜头最亮不会超过母版显示器峰值（source_max_pq）；个别片源 L1 写得比母版还高，按母版截断。
        let masterMax = Float(sourceMax) / 4095
        if masterMax > 0.3, meta.maxPQ > masterMax {
            meta.maxPQ = masterMax
            meta.avgPQ = min(meta.avgPQ, masterMax)
        }
        meta.trims = trims
        meta.sceneCut = sceneRefresh
        return meta
    }
}

/// 按位读取（大端），含指数哥伦布码。
struct BitReader {
    private let bytes: [UInt8]
    private(set) var position: Int

    init(_ bytes: [UInt8], start: Int = 0) {
        self.bytes = bytes
        position = start * 8
    }

    private struct End: Error {}

    mutating func bit() throws -> Bool { try bits(1) == 1 }

    mutating func bits(_ n: Int) throws -> UInt64 {
        guard n > 0 else { return 0 }
        guard position + n <= bytes.count * 8 else { throw End() }
        var value: UInt64 = 0
        var left = n
        while left > 0 {
            let byte = bytes[position >> 3]
            let offset = position & 7
            let take = min(8 - offset, left)
            let chunk = (UInt64(byte) >> UInt64(8 - offset - take)) & ((1 << UInt64(take)) - 1)
            if take == 64 { value = chunk } else { value = (value << UInt64(take)) | chunk }
            position += take
            left -= take
        }
        return value
    }

    mutating func ue() throws -> UInt64 {
        var zeros = 0
        while try !bit() {
            zeros += 1
            guard zeros < 32 else { throw End() }
        }
        return (UInt64(1) << UInt64(zeros)) - 1 + (try bits(zeros))
    }

    mutating func se() throws -> Int64 {
        let k = try ue()
        return k & 1 == 1 ? Int64((k + 1) / 2) : -Int64(k / 2)
    }

    mutating func align() { position = (position + 7) & ~7 }

    mutating func skip(_ n: Int) throws {
        guard position + n <= bytes.count * 8 else { throw End() }
        position += n
    }
}

/// 杜比视界档的逐帧元数据：转发服务器把这路流的初始化段与分段原样交给这里，解析出每帧的 RPU，
/// 按显示时间存起来；`HDRVideoView` 渲染每帧时按画面时间查。
///
/// 线程：`ingest` 在后台队列执行，查询在主线程；状态由锁保护。
final class DolbyVisionMetadataStore: @unchecked Sendable {
    static let shared = DolbyVisionMetadataStore()
    private static let log = Logger(subsystem: "com.wiliwili.mac", category: "DolbyVision")

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "twintv.dovi", qos: .utility)
    private var generation = 0
    private var timescale: UInt32 = 0
    private var lengthSize = 4
    /// 键：显示时间（毫秒）。
    private var frames: [Int: HDRSceneMetadata] = [:]
    private var sortedKeys: [Int] = []
    private var dirty = false
    private var frameDuration = 0.0417
    /// 元数据来源，状态行显示用（“杜比视界动态元数据” / “HDR Vivid 动态元数据”）。
    private var source = ""

    var sourceName: String {
        lock.lock()
        defer { lock.unlock() }
        return source
    }

    /// 起播前告诉这里这一路是什么 HDR（决定状态行的说法）。
    func prepare(source name: String) {
        lock.lock()
        source = name
        lock.unlock()
    }

    /// 是否在播杜比视界档（有元数据可查）。
    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !frames.isEmpty
    }

    /// 换视频时清空。
    func reset() {
        lock.lock()
        generation += 1
        timescale = 0
        frames.removeAll()
        sortedKeys.removeAll()
        dirty = false
        lock.unlock()
    }

    /// 转发服务器收到的一次完整响应（初始化段或一个分段）。
    func ingest(_ data: Data) {
        lock.lock()
        let gen = generation
        lock.unlock()
        queue.async { [self] in
            if let config = Self.parseInit(data) {
                Self.log.notice("DV init: timescale \(config.timescale) nal \(config.lengthSize)")
                lock.lock()
                if gen == generation {
                    timescale = config.timescale
                    lengthSize = config.lengthSize
                }
                lock.unlock()
                return
            }
            lock.lock()
            let ts = timescale, nalSize = lengthSize
            lock.unlock()
            guard ts > 0 else {
                Self.log.notice("DV segment before init (\(data.count) bytes)")
                return
            }
            let parsed = Self.parseSegment(data, timescale: ts, lengthSize: nalSize)
            guard !parsed.frames.isEmpty else {
                Self.log.notice("DV segment \(data.count) bytes: no RPU parsed")
                return
            }
            lock.lock()
            if gen == generation {
                for (t, m) in parsed.frames { frames[Int((t * 1000).rounded())] = m }
                if parsed.frameDuration > 0 { frameDuration = parsed.frameDuration }
                dirty = true
            }
            lock.unlock()
            Self.log.notice("RPU: \(parsed.frames.count) frames from segment")
        }
    }

    /// 显示时间 `seconds` 那一帧的元数据（允许半帧误差）；查不到返回 nil。
    func metadata(at seconds: Double) -> HDRSceneMetadata? {
        lock.lock()
        defer { lock.unlock() }
        guard !frames.isEmpty else { return nil }
        if dirty {
            sortedKeys = frames.keys.sorted()
            dirty = false
        }
        let target = Int(((seconds + frameDuration * 0.5) * 1000).rounded())
        // 最后一个 ≤ target 的键。
        var lo = 0, hi = sortedKeys.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if sortedKeys[mid] <= target {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard found >= 0 else { return nil }
        let key = sortedKeys[found]
        guard Double(target - key) / 1000 <= frameDuration * 1.5 else { return nil }
        return frames[key]
    }

    // MARK: - fMP4

    private struct InitConfig {
        let timescale: UInt32
        let lengthSize: Int
    }

    /// 初始化段：视频轨的 mdhd 时间刻度与 hvcC 里的 NAL 长度字段字节数。
    private static func parseInit(_ data: Data) -> InitConfig? {
        let bytes = [UInt8](data)
        guard bytes.count > 8, ["ftyp", "moov"].contains(String(decoding: bytes[4..<8], as: UTF8.self)),
            let mdhd = find("mdhd", in: bytes, from: 0) else { return nil }
        let c = mdhd + 4
        let version = bytes[c]
        let tsOffset = c + 4 + (version == 1 ? 16 : 8)
        guard tsOffset + 4 <= bytes.count else { return nil }
        let ts = readU32(bytes, tsOffset)
        var lengthSize = 4
        if let hvcc = find("hvcC", in: bytes, from: 0), hvcc + 4 + 22 <= bytes.count {
            lengthSize = Int(bytes[hvcc + 4 + 21] & 3) + 1
        }
        return ts > 0 ? InitConfig(timescale: ts, lengthSize: lengthSize) : nil
    }

    /// 一个分段（可能含多个 moof + mdat）：按 trun 逐个样本找 RPU NAL，返回（显示时间秒, 元数据）。
    static func parseSegment(_ data: Data, timescale: UInt32, lengthSize: Int)
        -> (frames: [(Double, HDRSceneMetadata)], frameDuration: Double)
    {
        let bytes = [UInt8](data)
        var out: [(Double, HDRSceneMetadata)] = []
        var lastDuration = 0.0
        var pos = 0
        var last: HDRSceneMetadata?
        while pos + 8 <= bytes.count {
            var size = Int(readU32(bytes, pos))
            let type = String(decoding: bytes[(pos + 4)..<(pos + 8)], as: UTF8.self)
            if size == 1, pos + 16 <= bytes.count { size = Int(readU64(bytes, pos + 8)) }
            if size == 0 { size = bytes.count - pos }
            guard size >= 8, pos + size <= bytes.count else { break }
            if type == "moof" {
                for sample in samples(inMoof: bytes, start: pos, size: size) {
                    let time = Double(sample.time) / Double(timescale)
                    lastDuration = Double(sample.duration) / Double(timescale)
                    if let meta = rpu(in: bytes, offset: sample.offset, size: sample.size, lengthSize: lengthSize) {
                        last = meta
                        out.append((time, meta))
                    } else if var prev = last {
                        // 沿用上一帧（RPU 偶尔省略时）。
                        prev.sceneCut = false
                        out.append((time, prev))
                    }
                }
            }
            pos += size
        }
        return (out, lastDuration)
    }

    private struct Sample {
        let offset: Int
        let size: Int
        let time: Int64
        let duration: UInt32
    }

    private static func samples(inMoof b: [UInt8], start: Int, size: Int) -> [Sample] {
        var result: [Sample] = []
        var p = start + 8
        let end = start + size
        while p + 8 <= end {
            let s = Int(readU32(b, p))
            guard s >= 8, p + s <= end else { break }
            if String(decoding: b[(p + 4)..<(p + 8)], as: UTF8.self) == "traf" {
                result += trafSamples(b, start: p, size: s, moofStart: start)
            }
            p += s
        }
        return result
    }

    private static func trafSamples(_ b: [UInt8], start: Int, size: Int, moofStart: Int) -> [Sample] {
        var baseOffset = moofStart
        var defaultDuration: UInt32 = 0
        var defaultSize: UInt32 = 0
        var decodeTime: Int64 = 0
        var result: [Sample] = []
        var p = start + 8
        let end = start + size
        while p + 8 <= end {
            let s = Int(readU32(b, p))
            guard s >= 8, p + s <= end else { break }
            let type = String(decoding: b[(p + 4)..<(p + 8)], as: UTF8.self)
            let version = b[p + 8]
            let flags = Int(b[p + 9]) << 16 | Int(b[p + 10]) << 8 | Int(b[p + 11])
            var q = p + 12
            switch type {
            case "tfhd":
                q += 4  // track_ID
                if flags & 0x1 != 0 {
                    baseOffset = Int(readU64(b, q))
                    q += 8
                }
                if flags & 0x2 != 0 { q += 4 }
                if flags & 0x8 != 0 {
                    defaultDuration = readU32(b, q)
                    q += 4
                }
                if flags & 0x10 != 0 { defaultSize = readU32(b, q) }
            case "tfdt":
                decodeTime = version == 1 ? Int64(readU64(b, q)) : Int64(readU32(b, q))
            case "trun":
                let count = Int(readU32(b, q))
                q += 4
                var dataOffset = 0
                if flags & 0x1 != 0 {
                    dataOffset = Int(Int32(bitPattern: readU32(b, q)))
                    q += 4
                }
                if flags & 0x4 != 0 { q += 4 }
                var offset = baseOffset + dataOffset
                for _ in 0..<count {
                    guard q <= end else { break }
                    var duration = defaultDuration, sampleSize = defaultSize
                    var cto: Int64 = 0
                    if flags & 0x100 != 0 {
                        duration = readU32(b, q)
                        q += 4
                    }
                    if flags & 0x200 != 0 {
                        sampleSize = readU32(b, q)
                        q += 4
                    }
                    if flags & 0x400 != 0 { q += 4 }
                    if flags & 0x800 != 0 {
                        let raw = readU32(b, q)
                        cto = version == 0 ? Int64(raw) : Int64(Int32(bitPattern: raw))
                        q += 4
                    }
                    result.append(Sample(offset: offset, size: Int(sampleSize), time: decodeTime + cto, duration: duration))
                    offset += Int(sampleSize)
                    decodeTime += Int64(duration)
                }
            default:
                break
            }
            p += s
        }
        return result
    }

    /// 在一个样本的长度前缀 NAL 序列里找 RPU（类型 62）或 HDR Vivid 的 SEI（类型 39）。
    private static func rpu(in b: [UInt8], offset: Int, size: Int, lengthSize: Int) -> HDRSceneMetadata? {
        guard offset >= 0, size > 0, offset + size <= b.count else { return nil }
        var p = offset
        let end = offset + size
        while p + lengthSize <= end {
            var n = 0
            for i in 0..<lengthSize { n = n << 8 | Int(b[p + i]) }
            p += lengthSize
            guard n > 0, p + n <= end else { return nil }
            let type = (b[p] >> 1) & 0x3F
            if type == 62 {
                return b.withUnsafeBufferPointer { DolbyVisionRPU.parse(nal: UnsafeBufferPointer(rebasing: $0[p..<(p + n)])) }
            }
            // HDR Vivid：前缀 SEI 里的 CUVA 元数据（同一帧可能有多个 SEI，找到就用）。
            if type == 39,
                let vivid = b.withUnsafeBufferPointer({ HDRVividSEI.parse(nal: UnsafeBufferPointer(rebasing: $0[p..<(p + n)])) })
            {
                return vivid
            }
            p += n
        }
        return nil
    }

    private static func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }

    private static func readU64(_ b: [UInt8], _ i: Int) -> UInt64 {
        UInt64(readU32(b, i)) << 32 | UInt64(readU32(b, i + 4))
    }

    private static func find(_ fourCC: String, in b: [UInt8], from: Int) -> Int? {
        let t = Array(fourCC.utf8)
        guard b.count >= 4, from <= b.count - 4 else { return nil }
        for i in from...(b.count - 4) where b[i] == t[0] && b[i + 1] == t[1] && b[i + 2] == t[2] && b[i + 3] == t[3] {
            return i
        }
        return nil
    }
}
