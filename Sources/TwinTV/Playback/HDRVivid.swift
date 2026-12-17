import Foundation

/// HDR Vivid（菁彩 HDR，CUVA 005）逐帧动态元数据：HEVC 前缀 SEI（NAL 39）里的 user_data_registered_itu_t_t35，
/// 国家码 0x26（中国）、提供方 0x0004、用途 0x0005。B 站画质 129。
///
/// 语法按 FFmpeg `dynamic_hdr_vivid.c`：只取第一个窗口的 MaxRGB 统计（最小 / 平均 / 方差 / 最大，12 位、PQ 域），
/// 相当于杜比视界的 L1，交给同一条三点曲线使用；HDR Vivid 自己的色调映射曲线参数不使用。
enum HDRVividSEI {
    /// `nal` 是去掉长度前缀后的整个 NAL（含 2 字节 NAL 头）。
    static func parse(nal: UnsafeBufferPointer<UInt8>) -> HDRSceneMetadata? {
        guard nal.count > 10, (nal[0] >> 1) & 0x3F == 39 else { return nil }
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
        // 依次读 SEI 消息：payloadType、payloadSize 都是“0xFF 累加 + 最后一字节”。
        var p = 0
        while p + 2 <= bytes.count, bytes[p] != 0x80 {
            var type = 0, size = 0
            while p < bytes.count, bytes[p] == 0xFF { type += 255; p += 1 }
            guard p < bytes.count else { return nil }
            type += Int(bytes[p]); p += 1
            while p < bytes.count, bytes[p] == 0xFF { size += 255; p += 1 }
            guard p < bytes.count else { return nil }
            size += Int(bytes[p]); p += 1
            guard p + size <= bytes.count else { return nil }
            if type == 4, size >= 8, bytes[p] == 0x26, bytes[p + 1] == 0x00, bytes[p + 2] == 0x04,
                bytes[p + 3] == 0x00, bytes[p + 4] == 0x05
            {
                return parseVivid(Array(bytes[(p + 5)..<(p + size)]))
            }
            p += size
        }
        return nil
    }

    private static func parseVivid(_ payload: [UInt8]) -> HDRSceneMetadata? {
        var r = BitReader(payload)
        guard let start = try? r.bits(8), (1...7).contains(start),
            let minimum = try? r.bits(12), let average = try? r.bits(12), (try? r.bits(12)) != nil,
            let maximum = try? r.bits(12), maximum > 0
        else { return nil }
        let maxPQ = Float(maximum) / 4095
        return HDRSceneMetadata(
            minPQ: min(Float(minimum) / 4095, maxPQ), avgPQ: min(Float(average) / 4095, maxPQ), maxPQ: maxPQ)
    }
}
