import AVFoundation
import Foundation
import Testing
@testable import TwinTV

@Suite("LDDC 多源双语歌词与 CPU 渲染调度测试")
struct LDDCAndCPUSchedulingTests {
    @Test("网易云搜索与双语歌词（lrc + tlyric）精确合并")
    func netEaseSearchAndBilingualMerge() throws {
        let searchJSON = """
        {
          "result": {
            "songs": [
              {
                "id": 186016,
                "name": "晴天",
                "artists": [{"name": "周杰伦"}],
                "album": {"name": "叶惠美"},
                "duration": 269000
              }
            ]
          }
        }
        """
        let hits = LyricsService.parseNetEaseSearch(Data(searchJSON.utf8))
        #expect(hits.count == 1)
        #expect(hits[0].provider == .netease)
        #expect(hits[0].trackName == "晴天")
        #expect(hits[0].artistName == "周杰伦")
        #expect(hits[0].duration == 269.0)

        let lyricJSON = """
        {
          "lrc": { "lyric": "[00:12.00]夜に駆ける\\n[00:20.00]騒がしい日々に" },
          "tlyric": { "lyric": "[00:12.10]向夜晚奔去\\n[00:20.00]在喧嚣的日子里" }
        }
        """
        let doc = try #require(LyricsService.parseNetEaseLyricPayload(Data(lyricJSON.utf8), title: "夜に駆ける", artist: "YOASOBI"))
        #expect(doc.isSynced)
        #expect(doc.hasTranslations)
        #expect(doc.lines.count == 2)
        #expect(doc.lines[0].text == "夜に駆ける")
        #expect(doc.lines[0].translation == "向夜晚奔去")
        #expect(doc.lines[1].translation == "在喧嚣的日子里")
    }

    @Test("LDDC 多因子评分优先匹配时长与歌手一致的版本")
    func lddcMatchScoringPrefersAccurateDurationAndArtist() {
        let exact = LRCSearchHit(
            id: "ne-1", provider: .netease, trackName: "Lemon", artistName: "米津玄師",
            albumName: "", duration: 255, syncedLyrics: "[00:01.00]夢ならば", translationLyrics: "[00:01.00]如果这是一场梦",
            plainLyrics: nil, fetchMeta: "1")
        let wrongCover = LRCSearchHit(
            id: "lr-2", provider: .lrclib, trackName: "Lemon (Piano Cover)", artistName: "Random",
            albumName: "", duration: 180, syncedLyrics: "[00:01.00]...", translationLyrics: nil,
            plainLyrics: nil, fetchMeta: nil)

        let s1 = LyricsService.matchScore(hit: exact, targetTrack: "Lemon", targetArtist: "米津玄師", targetDuration: 256)
        let s2 = LyricsService.matchScore(hit: wrongCover, targetTrack: "Lemon", targetArtist: "米津玄師", targetDuration: 256)
        #expect(s1 > s2 + 0.5)
    }

    @Test("CPU 调度档位正确限制弹幕与 HDR 帧率以降低占用")
    func cpuPowerModeFramerateCaps() {
        let balanced = RenderConditions(windowVisible: true, lowPower: false, thermal: .nominal, cpuMode: .balanced)
        #expect(RenderPolicy.decide(.danmaku, balanced) == RenderDecision(run: true, maxFPS: 60))
        #expect(RenderPolicy.decide(.hdr, balanced) == RenderDecision(run: true, maxFPS: 60))

        let efficiency = RenderConditions(windowVisible: true, lowPower: false, thermal: .nominal, cpuMode: .efficiency)
        #expect(RenderPolicy.decide(.danmaku, efficiency) == RenderDecision(run: true, maxFPS: 30))
        #expect(RenderPolicy.decide(.hdr, efficiency) == RenderDecision(run: true, maxFPS: 60))

        let performance = RenderConditions(windowVisible: true, lowPower: false, thermal: .nominal, cpuMode: .performance)
        #expect(RenderPolicy.decide(.danmaku, performance) == RenderDecision(run: true, maxFPS: nil))
        #expect(RenderPolicy.decide(.hdr, performance) == RenderDecision(run: true, maxFPS: nil))
    }

    @Test("正常播放期间 PlaybackControlsModel 不常驻挂载 32BGRA VideoOutput，保持零拷贝硬件直出")
    @MainActor
    func zeroCopyHardwareScanoutByDefault() {
        let model = PlaybackControlsModel()
        let player = AVPlayer()
        model.attach(player)
        #expect(!model.hasAttachedVideoOutput)
        model.detach()
        #expect(!model.hasAttachedVideoOutput)
    }

    @Test("CDNPolicy 识别 bcache/mcdn 等 PCDN 节点并放行优选官方高速镜像")
    func cdnPolicyPCDNAndMirrors() throws {
        let bcache = try #require(URL(string: "https://xy112x.bcache.bilivideo.cn/upgcxcode/01/02/test.m4s"))
        #expect(CDNPolicy.isPCDN(bcache))
        let redirected = CDNPolicy.vodURLs([bcache.absoluteString])
        #expect(redirected.count == 1)
        #expect(!CDNPolicy.isPCDN(redirected[0]))

        let akamai = try #require(URL(string: "https://upos-hz-mirrorakam.akamaized.net/upgcxcode/01/02/test.m4s"))
        #expect(CDNPolicy.isAllowedMediaHost(akamai))
    }
}
