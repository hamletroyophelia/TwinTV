import Foundation

/// HDR 档的动态范围信息，写进 master 的 `VIDEO-RANGE` 与 `SUPPLEMENTAL-CODECS`。
/// 判定规则与 BiliKit 的 VideoDynamicRangeParser 一致：
/// - 杜比视界：dvcC/dvvC 配置里 profile 8、兼容 ID 1 → PQ（db1p），兼容 ID 4 → HLG（db4h）；
///   profile 5（IPTPQc2，无兼容层）→ PQ，CODECS 直接写 dvh1.05.xx；
/// - 否则看 colr(nclx) 的传输特性：16 = PQ，18 = HLG；都不是则不是 HDR。
struct DynamicRange: Sendable {
    let range: String  // "PQ" / "HLG"
    let supplementalCodecs: String?
    /// 杜比视界 profile 5 没有可兼容的 HDR10 基础层，CODECS 本身就要写成 dvh1（否则会当普通 HEVC 解码，颜色错乱）。
    var codecsOverride: String? = nil

    var isDolbyVision: Bool {
        (codecsOverride ?? supplementalCodecs ?? "").hasPrefix("dvh1")
    }

    static func detect(initSegment data: Data) -> DynamicRange? {
        let bytes = [UInt8](data)
        if let i = find("dvcC", in: bytes) ?? find("dvvC", in: bytes), i + 4 + 5 <= bytes.count {
            let base = i + 4
            let bits = UInt16(bytes[base + 2]) << 8 | UInt16(bytes[base + 3])
            let profile = Int(bits >> 9)
            let level = Int((bits >> 3) & 0x3F)
            let compat = Int(bytes[base + 4] >> 4)
            guard (1...13).contains(level) else { return nil }
            if profile == 5 {
                return DynamicRange(
                    range: "PQ", supplementalCodecs: nil, codecsOverride: String(format: "dvh1.%02d.%02d", profile, level))
            }
            guard profile == 8 else { return nil }
            switch compat {
            case 1: return DynamicRange(range: "PQ", supplementalCodecs: String(format: "dvh1.%02d.%02d/db1p", profile, level))
            case 4: return DynamicRange(range: "HLG", supplementalCodecs: String(format: "dvh1.%02d.%02d/db4h", profile, level))
            default: return nil
            }
        }
        if let i = find("colr", in: bytes), i + 4 + 10 <= bytes.count,
            String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self) == "nclx"
        {
            let transfer = Int(bytes[i + 4 + 6]) << 8 | Int(bytes[i + 4 + 7])
            switch transfer {
            case 16: return DynamicRange(range: "PQ", supplementalCodecs: nil)
            case 18: return DynamicRange(range: "HLG", supplementalCodecs: nil)
            default: return nil
            }
        }
        return nil
    }

    /// 返回盒子类型 fourCC 的起始下标（类型字段之后即盒子内容）。
    private static func find(_ fourCC: String, in bytes: [UInt8]) -> Int? {
        let t = Array(fourCC.utf8)
        guard bytes.count >= 4 else { return nil }
        for i in 0...(bytes.count - 4) where bytes[i] == t[0] && bytes[i + 1] == t[1] && bytes[i + 2] == t[2] && bytes[i + 3] == t[3] {
            return i
        }
        return nil
    }
}
