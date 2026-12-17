import Foundation

/// fMP4 的 `sidx`（Segment Index）盒子，列出每个分段在文件里的字节位置与时长。
/// B 站 DASH 每路流是一个单文件 fMP4，`segment_base.index_range` 正好覆盖 sidx 盒子。
struct SegmentIndex: Sendable {
    struct Segment: Sendable {
        /// 分段在文件里的起始字节。
        let offset: Int
        let size: Int
        /// 秒。
        let duration: Double
    }

    let segments: [Segment]
    /// 第一个分段的起始媒体时间（秒），字幕的 X-TIMESTAMP-MAP 按它对齐。
    var earliestPresentationTime: Double = 0

    var totalDuration: Double { segments.reduce(0) { $0 + $1.duration } }
    var totalBytes: Int { segments.reduce(0) { $0 + $1.size } }

    /// 分段码率的峰值（bit/s），用作 HLS 的 BANDWIDTH；AVPlayer 用它做自适应码率判断。
    var peakBitRate: Int {
        segments.map { $0.duration > 0 ? Int(Double($0.size * 8) / $0.duration) : 0 }.max() ?? 0
    }

    var averageBitRate: Int {
        totalDuration > 0 ? Int(Double(totalBytes * 8) / totalDuration) : 0
    }

    enum ParseError: Error { case notSIDX, truncated, unsupportedReference }

    /// 解析 sidx。`boxStart` 是这段数据在文件中的起始偏移（即 index_range 的起点）。
    static func parse(_ data: Data, boxStart: Int) throws -> SegmentIndex {
        var r = ByteReader(data)
        let boxSize = Int(try r.u32())
        guard try r.fourCC() == "sidx" else { throw ParseError.notSIDX }
        let version = try r.u8()
        try r.skip(3)  // flags
        _ = try r.u32()  // reference_ID
        let timescale = Double(try r.u32())
        let firstOffset: Int
        let ept: UInt64
        if version == 0 {
            ept = UInt64(try r.u32())
            firstOffset = Int(try r.u32())
        } else {
            ept = try r.u64()
            firstOffset = Int(try r.u64())
        }
        try r.skip(2)  // reserved
        let count = Int(try r.u16())
        guard timescale > 0 else { throw ParseError.truncated }

        // 第一个分段紧跟在 sidx 盒子之后，再加 first_offset。
        var offset = boxStart + boxSize + firstOffset
        var segments: [Segment] = []
        segments.reserveCapacity(count)
        for _ in 0..<count {
            let ref = try r.u32()
            // 最高位为 1 表示引用的是下一级 sidx（分层索引），B 站不使用。
            guard ref & 0x8000_0000 == 0 else { throw ParseError.unsupportedReference }
            let size = Int(ref & 0x7FFF_FFFF)
            let duration = Double(try r.u32()) / timescale
            _ = try r.u32()  // SAP 信息
            segments.append(Segment(offset: offset, size: size, duration: duration))
            offset += size
        }
        return SegmentIndex(segments: segments, earliestPresentationTime: Double(ept) / timescale)
    }
}

/// 大端字节读取器。
struct ByteReader {
    private let data: Data
    private var position: Int

    init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    mutating func u8() throws -> UInt8 {
        guard position < data.endIndex else { throw SegmentIndex.ParseError.truncated }
        defer { position += 1 }
        return data[position]
    }

    mutating func u16() throws -> UInt16 { UInt16(try u8()) << 8 | UInt16(try u8()) }
    mutating func u32() throws -> UInt32 { UInt32(try u16()) << 16 | UInt32(try u16()) }
    mutating func u64() throws -> UInt64 { UInt64(try u32()) << 32 | UInt64(try u32()) }

    mutating func fourCC() throws -> String {
        let bytes = [try u8(), try u8(), try u8(), try u8()]
        return String(decoding: bytes, as: UTF8.self)
    }

    mutating func skip(_ n: Int) throws {
        guard position + n <= data.endIndex else { throw SegmentIndex.ParseError.truncated }
        position += n
    }
}
