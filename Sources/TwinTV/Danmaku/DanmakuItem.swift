import Foundation

/// 一条弹幕，移植自 wiliwili `DanmakuItem`（`view/danmaku_core.cpp`），并扩展支持 B 站逆向弹幕（Type 6）与高级特效弹幕（Type 7）。
///
/// XML 里的 `p` 属性：`时间,类型,字号,颜色,发送时间,弹幕池,用户hash,dmid,等级`。
/// 类型 1/2/3 为滚动，4 为底部，5 为顶部，6 为逆向滚动，7 为高级定位/路径/旋转/渐变特效弹幕。
struct DanmakuItem: Sendable {
    /// B 站 Type 7 高级特效弹幕参数。
    struct SpecialEffect: Sendable, Equatable {
        let startX: Double
        let startY: Double
        let endX: Double
        let endY: Double
        let startAlpha: Double
        let endAlpha: Double
        let duration: Double
        let moveDuration: Double
        let moveDelay: Double
        let zRotation: Double
        let yRotation: Double
        let outline: Bool
        let fontFamily: String
        let linearSpeed: Bool

        /// 坐标是否处于 0...1 归一化区间（否则按经典 672×438 舞台像素换算）。
        var isNormalized: Bool {
            abs(startX) <= 1.0 && abs(startY) <= 1.0 && abs(endX) <= 1.0 && abs(endY) <= 1.0
        }

        /// 计算经过 `elapsed` 秒后在指定容器尺寸下的位置与透明度。
        func state(at elapsed: Double, in size: CGSize) -> (point: CGPoint, alpha: Double) {
            let clampedElapsed = max(0, min(duration, elapsed))
            let totalProgress = duration > 0 ? clampedElapsed / duration : 1.0
            let alpha = startAlpha + (endAlpha - startAlpha) * totalProgress

            let moveProgress: Double
            if moveDuration <= 0 {
                moveProgress = clampedElapsed >= moveDelay ? 1.0 : 0.0
            } else if clampedElapsed <= moveDelay {
                moveProgress = 0.0
            } else {
                let raw = min(1.0, (clampedElapsed - moveDelay) / moveDuration)
                // 默认三次缓出，线性模式保持匀速。
                moveProgress = linearSpeed ? raw : (1.0 - pow(1.0 - raw, 3.0))
            }

            let sx = isNormalized ? startX * size.width : (startX / 672.0) * size.width
            let sy = isNormalized ? startY * size.height : (startY / 438.0) * size.height
            let ex = isNormalized ? endX * size.width : (endX / 672.0) * size.width
            let ey = isNormalized ? endY * size.height : (endY / 438.0) * size.height

            let x = sx + (ex - sx) * moveProgress
            let y = sy + (ey - sy) * moveProgress
            return (CGPoint(x: x, y: y), max(0, min(1, alpha)))
        }
    }

    let text: String
    /// 出现的媒体时间（秒）。
    let time: Double
    let type: Int
    /// 字号倍数：18/25/36 以 25 为 1.0。
    let fontScale: Double
    /// 0xRRGGBB
    let color: Int
    /// 弹幕等级 1-10，用于“屏蔽等级”过滤。
    let level: Int
    /// 这条弹幕的编号（点赞用）；直播弹幕与自己刚发的没有。
    let dmid: String
    /// B 站 Type 7 高级特效弹幕参数（非 Type 7 为 nil）。
    let special: SpecialEffect?

    var isDefaultColor: Bool { color & 0xFFFFFF == 0xFFFFFF }
    var isScroll: Bool { type >= 1 && type <= 3 }
    var isReverseScroll: Bool { type == 6 }
    var isSpecial: Bool { type == 7 && special != nil }

    private init(
        text: String,
        time: Double,
        type: Int,
        fontScale: Double,
        color: Int,
        level: Int,
        dmid: String,
        special: SpecialEffect? = nil
    ) {
        self.dmid = dmid
        self.text = text
        self.time = time
        self.type = type
        self.fontScale = fontScale
        self.color = color
        self.level = level
        self.special = special
    }

    /// 换掉正文（合并弹幕时加“×N”）。
    func with(text: String) -> DanmakuItem {
        DanmakuItem(text: text, time: time, type: type, fontScale: fontScale, color: color, level: level, dmid: dmid, special: special)
    }

    /// 直播弹幕：出现时间取到达时的播放器时间，滚动类型，默认字号。
    init(live text: String, time: Double, color: Int) {
        self.text = text
        self.time = time
        type = 1
        fontScale = 1
        self.color = color
        level = 10
        dmid = ""
        special = nil
    }

    /// 从 v2 分段 Protobuf 弹幕字段构造（官网同源全量弹幕）。
    init?(protoText: String, progressMs: Int, mode: Int, fontSize: Int, color: Int, level: Int, dmid: String) {
        let time = Double(max(0, progressMs)) / 1000.0
        self.time = time
        self.type = mode
        self.fontScale = max(0.4, min(4.0, Double(fontSize > 0 ? fontSize : 25) / 25.0))
        self.color = color
        self.level = level
        self.dmid = dmid
        if mode == 7, let parsed = Self.parseSpecialEffect(from: protoText) {
            self.text = parsed.content
            self.special = parsed.effect
        } else {
            guard !protoText.isEmpty else { return nil }
            self.text = protoText
            self.special = nil
        }
    }

    init?(text: String, attributes: String) {
        let attrs = attributes.split(separator: ",", omittingEmptySubsequences: false)
        guard attrs.count >= 9, let time = Double(attrs[0]), let type = Int(attrs[1]) else { return nil }
        self.time = time
        self.type = type
        fontScale = max(0.4, min(4.0, (Double(attrs[2]) ?? 25) / 25))
        color = Int(attrs[3]) ?? 0xFFFFFF
        level = Int(attrs[8]) ?? 0
        dmid = String(attrs[7])

        if type == 7, let parsed = Self.parseSpecialEffect(from: text) {
            self.text = parsed.content
            self.special = parsed.effect
        } else {
            self.text = text
            self.special = nil
        }
    }

    /// 解析 B 站 Type 7 高级弹幕 JSON 数组：
    /// `[startX, startY, "startAlpha-endAlpha", durationSec, "content", zRot, yRot, endX, endY, moveDurMs, moveDelayMs, outline, "font", linear]`
    static func parseSpecialEffect(from rawText: String) -> (content: String, effect: SpecialEffect)? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["),
              let data = trimmed.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
              arr.count >= 5
        else { return nil }

        func num(_ idx: Int, default def: Double) -> Double {
            guard idx < arr.count else { return def }
            if let d = arr[idx] as? Double { return d }
            if let i = arr[idx] as? Int { return Double(i) }
            if let s = arr[idx] as? String, let d = Double(s) { return d }
            return def
        }

        let startX = num(0, default: 0.5)
        let startY = num(1, default: 0.5)
        let alphaStr = (arr[2] as? String) ?? "1-1"
        let alphaParts = alphaStr.split(separator: "-").compactMap { Double($0) }
        let startAlpha = max(0, min(1, alphaParts.first ?? 1.0))
        let endAlpha = max(0, min(1, alphaParts.count > 1 ? alphaParts[1] : startAlpha))
        let duration = max(0.2, min(30.0, num(3, default: 4.0)))
        let rawContent = (arr[4] as? String) ?? ""
        let content = rawContent
            .replacingOccurrences(of: "/n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }

        let zRotation = num(5, default: 0)
        let yRotation = num(6, default: 0)
        let endX = arr.count > 7 ? num(7, default: startX) : startX
        let endY = arr.count > 8 ? num(8, default: startY) : startY
        let moveDurationMs = arr.count > 9 ? num(9, default: duration * 1000) : duration * 1000
        let moveDelayMs = arr.count > 10 ? num(10, default: 0) : 0
        let outline = arr.count > 11 ? (num(11, default: 1) != 0) : true
        let fontFamily = (arr.count > 12 ? (arr[12] as? String) : nil) ?? ""
        let linearSpeed = arr.count > 13 ? (num(13, default: 0) != 0) : false

        return (
            content,
            SpecialEffect(
                startX: startX,
                startY: startY,
                endX: endX,
                endY: endY,
                startAlpha: startAlpha,
                endAlpha: endAlpha,
                duration: duration,
                moveDuration: max(0, moveDurationMs / 1000.0),
                moveDelay: max(0, moveDelayMs / 1000.0),
                zRotation: zRotation,
                yRotation: yRotation,
                outline: outline,
                fontFamily: fontFamily,
                linearSpeed: linearSpeed))
    }
}

/// 解析 `/x/v1/dm/list.so` 返回的 XML：`<d p="...">正文</d>`。
final class DanmakuXMLParser: NSObject, XMLParserDelegate {
    private var items: [DanmakuItem] = []
    private var currentAttributes: String?
    private var currentText = ""

    static func parse(_ data: Data) -> [DanmakuItem] {
        let delegate = DanmakuXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items.sorted { $0.time < $1.time }
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "d" {
            currentAttributes = attributeDict["p"]
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentAttributes != nil { currentText += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "d", let attrs = currentAttributes {
            if let item = DanmakuItem(text: currentText, attributes: attrs) { items.append(item) }
            currentAttributes = nil
        }
    }
}

/// 零依赖纯 Swift Protobuf 解码器：解析 B 站官网 `/x/v2/dm/web/seg.so` 返回的 `DmSegMobileReply`。
///
/// 相比旧版 `/x/v1/dm/list.so` XML（整部视频常被截断在几百条），v2 分段接口每 6 分钟返回数千条完整弹幕，
/// 弹幕密度与 B 站官网一致。
enum DanmakuProtobufParser {
    static func parse(_ data: Data) -> [DanmakuItem] {
        var reader = WireReader(data: data)
        var items: [DanmakuItem] = []
        while reader.hasMore {
            guard let (field, wireType) = reader.readTag() else { break }
            if field == 1, wireType == 2 {
                guard let elemData = reader.readBytes() else { break }
                if let item = parseElem(elemData) { items.append(item) }
            } else {
                guard reader.skip(wireType: wireType) else { break }
            }
        }
        return items.sorted { $0.time < $1.time }
    }

    private static func parseElem(_ data: Data) -> DanmakuItem? {
        var reader = WireReader(data: data)
        var id: UInt64 = 0
        var idStr = ""
        var progressMs = 0
        var mode = 1
        var fontSize = 25
        var color = 0xFFFFFF
        var content = ""
        var weight = 1

        while reader.hasMore {
            guard let (field, wireType) = reader.readTag() else { break }
            switch (field, wireType) {
            case (1, 0): id = reader.readVarint() ?? 0
            case (2, 0): progressMs = Int(Int64(bitPattern: reader.readVarint() ?? 0))
            case (3, 0): mode = Int(Int64(bitPattern: reader.readVarint() ?? 1))
            case (4, 0): fontSize = Int(Int64(bitPattern: reader.readVarint() ?? 25))
            case (5, 0): color = Int(reader.readVarint() ?? 0xFFFFFF)
            case (7, 2):
                if let bytes = reader.readBytes() {
                    content = String(decoding: bytes, as: UTF8.self)
                }
            case (9, 0): weight = Int(Int64(bitPattern: reader.readVarint() ?? 1))
            case (12, 2):
                if let bytes = reader.readBytes() {
                    idStr = String(decoding: bytes, as: UTF8.self)
                }
            default:
                guard reader.skip(wireType: wireType) else { return nil }
            }
        }
        return DanmakuItem(
            protoText: content,
            progressMs: progressMs,
            mode: mode,
            fontSize: fontSize,
            color: color,
            level: weight,
            dmid: id > 0 ? String(id) : idStr)
    }

    private struct WireReader {
        let bytes: [UInt8]
        var offset = 0

        init(data: Data) { self.bytes = [UInt8](data) }
        var hasMore: Bool { offset < bytes.count }

        mutating func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while offset < bytes.count {
                let b = bytes[offset]
                offset += 1
                result |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { return result }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }

        mutating func readTag() -> (field: Int, wireType: Int)? {
            guard let v = readVarint() else { return nil }
            return (Int(v >> 3), Int(v & 0x07))
        }

        mutating func readBytes() -> Data? {
            guard let len = readVarint() else { return nil }
            let count = Int(len)
            guard count >= 0, offset + count <= bytes.count else { return nil }
            let slice = Data(bytes[offset..<(offset + count)])
            offset += count
            return slice
        }

        mutating func skip(wireType: Int) -> Bool {
            switch wireType {
            case 0: return readVarint() != nil
            case 1:
                guard offset + 8 <= bytes.count else { return false }
                offset += 8
                return true
            case 2: return readBytes() != nil
            case 5:
                guard offset + 4 <= bytes.count else { return false }
                offset += 4
                return true
            default:
                return false
            }
        }
    }
}

extension BiliAPI {
    static let videoDanmaku = apiBase + "/x/v1/dm/list.so"
    static let videoDanmakuSeg = apiBase + "/x/v2/dm/web/seg.so"

    /// 拉取指定分段范围（每段 6 分钟 = 360 秒）的官网 v2 Protobuf 全量弹幕；若第 1 段为空则自动回退到 XML。
    static func getDanmakuSegments(cid: UInt64, segments: ClosedRange<Int>) async -> [DanmakuItem] {
        guard cid > 0 else { return [] }
        return await withTaskGroup(of: [DanmakuItem].self) { group in
            for idx in segments {
                group.addTask {
                    guard let data = try? await BiliHTTP.shared.get(
                        videoDanmakuSeg,
                        [("type", "1"), ("oid", String(cid)), ("segment_index", String(idx))]
                    ), !data.isEmpty else { return [] }
                    return DanmakuProtobufParser.parse(data)
                }
            }
            var all: [DanmakuItem] = []
            for await part in group { all += part }
            return deduplicateAndSort(all)
        }
    }

    /// 视频弹幕：优先使用官网 `/x/v2/dm/web/seg.so` 分段全量弹幕（默认先取前 3 段覆盖 18 分钟，长视频可续拉），
    /// 若失败或为空自动回退 `/x/v1/dm/list.so` XML。
    static func getDanmaku(cid: UInt64, durationSeconds: Double = 0) async throws -> [DanmakuItem] {
        let segCount: Int
        if durationSeconds > 0 {
            segCount = max(1, min(20, Int(ceil(durationSeconds / 360.0))))
        } else {
            segCount = 3
        }
        let v2 = await getDanmakuSegments(cid: cid, segments: 1...segCount)
        if !v2.isEmpty { return v2 }
        let data = try await BiliHTTP.shared.get(videoDanmaku, [("oid", String(cid))])
        return DanmakuXMLParser.parse(data)
    }

    /// 按 dmid 去重并按出现时间排序（合并多分段时使用）。
    static func deduplicateAndSort(_ items: [DanmakuItem]) -> [DanmakuItem] {
        var seen = Set<String>()
        var out: [DanmakuItem] = []
        out.reserveCapacity(items.count)
        for item in items {
            if !item.dmid.isEmpty {
                guard seen.insert(item.dmid).inserted else { continue }
            }
            out.append(item)
        }
        return out.sorted { $0.time < $1.time }
    }
}
