import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import TwinTV

@Suite("B 站 v2 分段 Protobuf 弹幕与进度条缩略图测试")
struct DanmakuProtobufAndSeekTests {
    /// 手工编码极简 Protobuf wire bytes 用于离线测试解析器。
    private func appendVarint(_ v: UInt64, to out: inout [UInt8]) {
        var n = v
        while true {
            if n < 0x80 {
                out.append(UInt8(n))
                break
            } else {
                out.append(UInt8((n & 0x7F) | 0x80))
                n >>= 7
            }
        }
    }

    private func encodeElem(
        id: UInt64,
        progressMs: Int,
        mode: Int,
        fontSize: Int,
        color: UInt32,
        content: String,
        weight: Int
    ) -> [UInt8] {
        var elem: [UInt8] = []
        // field 1: id (varint)
        appendVarint((1 << 3) | 0, to: &elem); appendVarint(id, to: &elem)
        // field 2: progress (varint ms)
        appendVarint((2 << 3) | 0, to: &elem); appendVarint(UInt64(progressMs), to: &elem)
        // field 3: mode (varint)
        appendVarint((3 << 3) | 0, to: &elem); appendVarint(UInt64(mode), to: &elem)
        // field 4: fontsize (varint)
        appendVarint((4 << 3) | 0, to: &elem); appendVarint(UInt64(fontSize), to: &elem)
        // field 5: color (varint)
        appendVarint((5 << 3) | 0, to: &elem); appendVarint(UInt64(color), to: &elem)
        // field 7: content (length-delimited UTF-8)
        let utf8 = Array(content.utf8)
        appendVarint((7 << 3) | 2, to: &elem)
        appendVarint(UInt64(utf8.count), to: &elem)
        elem += utf8
        // field 9: weight (varint)
        appendVarint((9 << 3) | 0, to: &elem); appendVarint(UInt64(weight), to: &elem)
        return elem
    }

    @Test("DanmakuProtobufParser 准确解码 v2 DmSegMobileReply（含普通、彩色、Type 7 特效弹幕）")
    func parseProtobufDmSegReply() {
        let e1 = encodeElem(id: 10001, progressMs: 12_500, mode: 1, fontSize: 25, color: 0xFFFFFF, content: "前方高能", weight: 8)
        let e2 = encodeElem(id: 10002, progressMs: 3_200, mode: 5, fontSize: 36, color: 0xFF6699, content: "空降成功", weight: 9)
        let specialText = #"[0.5, 0.5, "1-0", 3.0, "特效字幕"]"#
        let e3 = encodeElem(id: 10003, progressMs: 25_000, mode: 7, fontSize: 25, color: 0x00FFFF, content: specialText, weight: 10)

        var reply: [UInt8] = []
        for elem in [e1, e2, e3] {
            appendVarint((1 << 3) | 2, to: &reply)
            appendVarint(UInt64(elem.count), to: &reply)
            reply += elem
        }

        let items = DanmakuProtobufParser.parse(Data(reply))
        #expect(items.count == 3)
        // 按时间升序排列
        #expect(items[0].dmid == "10002")
        #expect(abs(items[0].time - 3.2) < 0.001)
        #expect(items[0].type == 5)
        #expect(items[0].color == 0xFF6699)

        #expect(items[1].dmid == "10001")
        #expect(items[1].text == "前方高能")
        #expect(items[1].level == 8)

        #expect(items[2].dmid == "10003")
        #expect(items[2].isSpecial)
        #expect(items[2].text == "特效字幕")
    }

    @Test("DanmakuProtobufParser 在 field 1 缺失时回退 field 12 (idStr)")
    func parseProtobufIdStrFallback() {
        var elem: [UInt8] = []
        appendVarint((2 << 3) | 0, to: &elem); appendVarint(5_000, to: &elem)
        appendVarint((3 << 3) | 0, to: &elem); appendVarint(1, to: &elem)
        let text = Array("回退编号".utf8)
        appendVarint((7 << 3) | 2, to: &elem); appendVarint(UInt64(text.count), to: &elem); elem += text
        let idStr = Array("98765432109876".utf8)
        appendVarint((12 << 3) | 2, to: &elem); appendVarint(UInt64(idStr.count), to: &elem); elem += idStr

        var reply: [UInt8] = []
        appendVarint((1 << 3) | 2, to: &reply); appendVarint(UInt64(elem.count), to: &reply); reply += elem

        let items = DanmakuProtobufParser.parse(Data(reply))
        #expect(items.count == 1)
        #expect(items[0].dmid == "98765432109876")
    }

    @Test("BiliAPI.bv2av 与 PBP 新版 modules.params.data 解析正确")
    func bv2avAndPbpLoaderParsing() throws {
        #expect(BiliAPI.bv2av("BV1GJ411x7h7") == 80_433_022)
        #expect(BiliAPI.bv2av("BV1ZfSszkEgj") == 117_839_121_875_959)
        #expect(BiliAPI.bv2av("av12345") == nil)

        let loaderJSON = """
        {
          "modules": [
            {
              "name": "pbp",
              "version": "3.6.2",
              "params": {
                "data": {
                  "step_sec": 9,
                  "events": { "default": [0, 50, 100, 25] }
                }
              }
            }
          ]
        }
        """
        let parsed = try #require(BiliAPI.parseDanmakuDensity(Data(loaderJSON.utf8)))
        #expect(parsed.step == 9)
        #expect(parsed.values == [0, 0.5, 1.0, 0.25])

        let legacyJSON = #"{"step_sec": 5, "events": {"default": [10, 20, 40]}}"#
        let legacy = try #require(BiliAPI.parseDanmakuDensity(Data(legacyJSON.utf8)))
        #expect(legacy.step == 5)
        #expect(legacy.values == [0.25, 0.5, 1.0])
    }

    @Test("BiliAPI.deduplicateAndSort 合并多分段时按 dmid 去重并排序")
    func deduplicateSegments() throws {
        let a = try #require(DanmakuItem(protoText: "第一条", progressMs: 10_000, mode: 1, fontSize: 25, color: 0xFFFFFF, level: 5, dmid: "42"))
        let dup = try #require(DanmakuItem(protoText: "第一条", progressMs: 10_000, mode: 1, fontSize: 25, color: 0xFFFFFF, level: 5, dmid: "42"))
        let earlier = try #require(DanmakuItem(protoText: "更早一条", progressMs: 2_000, mode: 1, fontSize: 25, color: 0xFFFFFF, level: 5, dmid: "41"))

        let merged = BiliAPI.deduplicateAndSort([a, dup, earlier])
        #expect(merged.map(\.dmid) == ["41", "42"])
    }

    @Test("VideoShot.frame 跨页二分定位雪碧图坐标正确")
    func videoShotFrameLookup() throws {
        let p0 = try #require(URL(string: "https://i0.hdslb.com/bfs/shot0.jpg"))
        let p1 = try #require(URL(string: "https://i0.hdslb.com/bfs/shot1.jpg"))
        // 2x2 = 每页 4 格，共 6 格（0, 10, 20, 30, 40, 50 秒）
        let shot = VideoShot(images: [p0, p1], times: [0, 10, 20, 30, 40, 50], cols: 2, rows: 2, width: 160, height: 90)

        let f0 = try #require(shot.frame(at: 15))
        #expect(f0.image == p0 && f0.col == 1 && f0.row == 0)

        let f1 = try #require(shot.frame(at: 45))
        #expect(f1.image == p1 && f1.col == 0 && f1.row == 0)

        let f2 = try #require(shot.frame(at: 55))
        #expect(f2.image == p1 && f2.col == 1 && f2.row == 0)
    }

    @Test("本地弹幕热力图正确聚合高能峰值并进行高斯平滑")
    func localDanmakuHeatmapAndHeatIntensity() throws {
        var items: [DanmakuItem] = []
        // 在 50 秒附近集中 20 条高能弹幕，其余时间稀疏分布
        for i in 0..<20 {
            let item = try #require(DanmakuItem(
                protoText: "高能\(i)", progressMs: 50_000 + i * 50, mode: 1, fontSize: 25,
                color: 0xFFFFFF, level: 8, dmid: "h\(i)"))
            items.append(item)
        }
        items.append(try #require(DanmakuItem(protoText: "开头", progressMs: 5_000, mode: 1, fontSize: 25, color: 0xFFFFFF, level: 5, dmid: "s1")))

        let map = try #require(SeekBarExtras.buildDanmakuHeatmap(from: items, duration: 100.0, buckets: 20))
        #expect(map.values.count == 20)
        // 峰值在 50 秒（第 10 桶）且归一化为 1.0
        #expect(map.values[10] == 1.0)
        // 相邻桶经过高斯平滑后大于 0
        #expect(map.values[9] > 0.1)

        var extras = SeekBarExtras()
        extras.density = map.values
        extras.densityStep = map.step
        let peakHeat = try #require(extras.heatIntensity(at: 50.0, duration: 100.0))
        #expect(peakHeat.score >= 0.85)
        #expect(peakHeat.label == "弹幕高能")
    }

    @Test("YouTubeAPI.parseWatchInfo 正确解析高频播放曲线（Most Replayed）")
    func parseYouTubeMostReplayedCurve() throws {
        let json: [String: Any] = [
            "playerOverlays": [
                "playerOverlayRenderer": [
                    "decoratedPlayerBarRenderer": [
                        "decoratedPlayerBarRenderer": [
                            "playerBar": [
                                "multiMarkersPlayerBarRenderer": [
                                    "markersMap": [
                                        [
                                            "key": "HEATSEEKER",
                                            "value": [
                                                "heatmap": [
                                                    "heatmapRenderer": [
                                                        "heatMarkers": [
                                                            ["heatMarkerRenderer": ["timeRangeStartMillis": 20000, "heatMarkerIntensityScoreNormalized": 0.4]],
                                                            ["heatMarkerRenderer": ["timeRangeStartMillis": 0, "heatMarkerIntensityScoreNormalized": 0.2]],
                                                            ["heatMarkerRenderer": ["timeRangeStartMillis": 10000, "heatMarkerIntensityScoreNormalized": 0.8]],
                                                            ["heatMarkerRenderer": ["timeRangeStartMillis": 30000, "heatMarkerIntensityScoreNormalized": 1.0]],
                                                            ["heatMarkerRenderer": ["timeRangeStartMillis": 40000, "heatMarkerIntensityScoreNormalized": 0.5]],
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let info = YouTubeAPI.parseWatchInfo(json, videoID: "dQw4w9WgXcQ")
        #expect(info.mostReplayed.count == 5)
        #expect(abs(info.mostReplayed[0] - 0.2) < 0.001)
        #expect(abs(info.mostReplayed[3] - 1.0) < 0.001)

        var extras = SeekBarExtras()
        extras.replayCurve = info.mostReplayed
        let heat = try #require(extras.heatIntensity(at: 30.0, duration: 40.0))
        #expect(heat.label == "高频播放")
        #expect(heat.score >= 0.99)
    }

    @Test("PlaybackSession.chooseCodec 同档画质优先选择编码效率更高的 HEVC 而非压缩感更重的 AVC")
    func chooseCodecPrefersHigherVisualEfficiency() throws {
        let saved = UserDefaults.standard.object(forKey: PlaybackSession.codecPreferenceKey)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: PlaybackSession.codecPreferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: PlaybackSession.codecPreferenceKey)
            }
        }
        UserDefaults.standard.set("auto", forKey: PlaybackSession.codecPreferenceKey)

        // 同为 1080P (id = 80)：HEVC 2.2Mbps 等效画质 (3.3M) > AVC 3.0Mbps (3.0M)
        let json = """
        [
            {"id":80,"baseUrl":"https://example.com/avc.m4s","bandwidth":3000000,"codecs":"avc1.640028","width":1920,"height":1080,"frameRate":"30","codecid":7},
            {"id":80,"baseUrl":"https://example.com/hevc.m4s","bandwidth":2200000,"codecs":"hev1.1.6.L120.90","width":1920,"height":1080,"frameRate":"30","codecid":12}
        ]
        """
        let streams = try JSONDecoder().decode([DashStream].self, from: Data(json.utf8))
        if PlaybackSession.hardwareDecodes(.hevc) {
            #expect(PlaybackSession.chooseCodec(streams) == .hevc)
        }
    }

    @Test("BiliAPI.parseVideoShot 兼容无 index 响应并按时长均匀定位，且雪碧图请求带 B 站 Referer")
    func videoShotWithoutIndexAndRefererHeaders() throws {
        let json = """
        {
            "code": 0,
            "data": {
                "image": ["//i0.hdslb.com/bfs/videoshot/sample_0.jpg"],
                "img_x_len": 10,
                "img_y_len": 10,
                "img_x_size": 160,
                "img_y_size": 90
            }
        }
        """
        let shot = try #require(BiliAPI.parseVideoShot(Data(json.utf8)))
        #expect(shot.images.count == 1)
        #expect(shot.times.isEmpty)

        // 中间时刻（50%）应定位到第 50 格（row = 5, col = 0）
        let mid = try #require(shot.frame(at: 100, duration: 200))
        #expect(mid.row == 5)
        #expect(mid.col == 0)

        let req = ImagePipeline.makeRequest(for: shot.images[0])
        #expect(req.value(forHTTPHeaderField: "Referer") == "https://www.bilibili.com/")
        #expect((req.value(forHTTPHeaderField: "User-Agent") ?? "").contains("Safari"))

        let hd = ImagePipeline.makeRequest(for: try #require(URL(string: "https://bimp.hdslb.com/videoshotpvhdboss/1.jpg")))
        #expect(hd.value(forHTTPHeaderField: "Referer") == "https://www.bilibili.com/")
    }

    @Test("pvdata 大端时间表定位到对应格子，URL 形式留给后续下载")
    func videoShotPVDataTimestamps() throws {
        let bin = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x0A, 0x00, 0x14])
        #expect(VideoShot.times(fromPVData: bin) == [0, 10, 20])

        let json = """
        {
            "code": 0,
            "data": {
                "image": ["//bimp.hdslb.com/videoshotpvhdboss/1.jpg"],
                "index": [],
                "pvdata": "\(bin.base64EncodedString())",
                "img_x_len": 2,
                "img_y_len": 2,
                "img_x_size": 2,
                "img_y_size": 2
            }
        }
        """
        let shot = try #require(BiliAPI.parseVideoShot(Data(json.utf8)))
        let frame = try #require(shot.frame(at: 12))
        #expect(frame.col == 1)
        #expect(frame.row == 0)

        let linked = """
        {
            "code": 0,
            "data": {
                "image": ["//bimp.hdslb.com/videoshotpvhdboss/1.jpg"],
                "pvdata": "//boss.hdslb.com/videoshotpvhdboss/1.bin",
                "img_x_len": 10,
                "img_y_len": 10,
                "img_x_size": 160,
                "img_y_size": 90
            }
        }
        """
        let remote = try #require(BiliAPI.parseVideoShot(Data(linked.utf8)))
        #expect(remote.times.isEmpty)
        #expect(remote.pvdataURL?.host == "boss.hdslb.com")
    }

    @Test("雪碧图按左上角格子裁切，得到的是该格的颜色而不是空白")
    func spriteCropKeepsTheRequestedCell() throws {
        let sheet = try makeSpriteSheet()
        let cell = try #require(VideoShotCache.crop(sheet, cellWidth: 2, cellHeight: 2, cols: 2, rows: 2, col: 1, row: 0))
        let pixel = try #require(topLeftPixel(cell))
        #expect(pixel.r == 0)
        #expect(pixel.g == 255)
        #expect(pixel.b == 0)

        let bottom = try #require(VideoShotCache.crop(sheet, cellWidth: 2, cellHeight: 2, cols: 2, rows: 2, col: 0, row: 1))
        let blue = try #require(topLeftPixel(bottom))
        #expect(blue.b == 255)
        #expect(blue.r == 0)
    }

    @Test("超大 4800x2700 雪碧图经 decodeSprite 限幅至 2400px 仍保持正确网格比例与裁切")
    func oversizedHDSpriteDecodeAndCrop() throws {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4800, pixelsHigh: 2700,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let decoded = try #require(ImagePipeline.decodeSprite(png))
        #expect(decoded.width == 2400)
        #expect(decoded.height == 1350)
        let cell = try #require(VideoShotCache.crop(decoded, cellWidth: 160, cellHeight: 90, cols: 10, rows: 10, col: 5, row: 4))
        #expect(cell.width == 240)
        #expect(cell.height == 135)
    }

    /// 4×4 雪碧图，2×2 格。第一行红/绿，第二行蓝/白。字节序从上到下，和 CGImage 一致。
    private func makeSpriteSheet() throws -> CGImage {
        let width = 4
        let height = 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        func fill(col: Int, row: Int, r: UInt8, g: UInt8, b: UInt8) {
            for y in (row * 2)..<(row * 2 + 2) {
                for x in (col * 2)..<(col * 2 + 2) {
                    let i = (y * width + x) * 4
                    pixels[i] = r
                    pixels[i + 1] = g
                    pixels[i + 2] = b
                    pixels[i + 3] = 255
                }
            }
        }
        fill(col: 0, row: 0, r: 255, g: 0, b: 0)
        fill(col: 1, row: 0, r: 0, g: 255, b: 0)
        fill(col: 0, row: 1, r: 0, g: 0, b: 255)
        fill(col: 1, row: 1, r: 255, g: 255, b: 255)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            Issue.record("无法生成测试雪碧图")
            throw CancellationError()
        }
        return image
    }

    private func topLeftPixel(_ image: CGImage) -> (r: UInt8, g: UInt8, b: UInt8)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drew = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        return (buffer[0], buffer[1], buffer[2])
    }
}
