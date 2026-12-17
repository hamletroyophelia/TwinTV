import Foundation
import Testing
@testable import TwinTV

@Suite("音乐模式、同步歌词与双语字幕测试")
struct MusicAndLyricsTests {
    @Test("LRC 解析支持多时间戳、同时间戳双语配对与二分查找高亮行")
    func parseBilingualLRCAndBinarySearch() {
        let lrc = """
        [ti:Demo Song]
        [00:10.00]Hello world
        [00:10.00]你好世界
        [00:25.50][01:00.00]Chorus line
        [00:25.50][01:00.00]副歌歌词
        """
        let doc = LyricsDocument.parseLRC(lrc, title: "Demo Song", artist: "Artist")
        #expect(doc.isSynced)
        #expect(doc.hasTranslations)
        #expect(doc.lines.count == 3)

        #expect(doc.lines[0].text == "Hello world")
        #expect(doc.lines[0].translation == "你好世界")
        #expect(doc.lines[1].time == 25.5)
        #expect(doc.lines[2].time == 60.0)
        #expect(doc.lines[2].translation == "副歌歌词")

        #expect(doc.activeLineIndex(at: 5.0) == nil)
        #expect(doc.activeLineIndex(at: 12.0) == 0)
        #expect(doc.activeLineIndex(at: 30.0) == 1)
        #expect(doc.activeLineIndex(at: 61.0) == 2)
        // 正向时间偏移让歌词提前高亮
        #expect(doc.activeLineIndex(at: 9.0, offset: 1.5) == 0)
    }

    @Test("原生双语字幕合并与 SubtitleTranslator.addNativeBilingual 准确时间对齐")
    func nativeBilingualSubtitleMerge() {
        let en = SubtitleTrack(
            name: "English",
            language: "en-US",
            lines: [
                (1.0, 4.0, "Welcome back"),
                (5.0, 8.0, "Let's listen to music"),
            ])
        let zh = SubtitleTrack(
            name: "中文",
            language: "zh-CN",
            lines: [
                (1.1, 4.1, "欢迎回来"),
                (5.2, 8.1, "一起来听音乐"),
            ])

        let enriched = SubtitleTranslator.addNativeBilingual(
            to: [en, zh],
            bilingualEnabled: true,
            target: Locale.Language(identifier: "zh-Hans"))
        #expect(enriched.count == 3)
        let bilingual = enriched.last
        #expect(bilingual?.language.contains("-x-bilingual") == true)
        #expect(bilingual?.lines.count == 2)
        #expect(bilingual?.lines[0].text == "Welcome back\n欢迎回来")
        #expect(bilingual?.lines[1].text == "Let's listen to music\n一起来听音乐")

        let doc = LyricsDocument.fromSubtitleTracks([en, zh])
        #expect(doc?.hasTranslations == true)
        #expect(doc?.lines.first?.text == "Welcome back")
        #expect(doc?.lines.first?.translation == "欢迎回来")
    }

    @Test("YouTubeTimedText.parseJSON3 正确解析并清理换行")
    func parseYouTubeJSON3() {
        let json = """
        {
          "events": [
            { "tStartMs": 1200, "dDurationMs": 2800, "segs": [{"utf8": "First "}, {"utf8": "line\\npart"}] },
            { "tStartMs": 5000, "dDurationMs": 3000, "segs": [{"utf8": "   "}] },
            { "tStartMs": 6000, "dDurationMs": 2500, "segs": [{"utf8": "Second line"}] }
          ]
        }
        """
        let lines = YouTubeTimedText.parseJSON3(Data(json.utf8))
        #expect(lines.count == 2)
        #expect(lines[0].from == 1.2)
        #expect(lines[0].to == 4.0)
        #expect(lines[0].text == "First line part")
        #expect(lines[1].text == "Second line")
    }

    @Test("LyricsService.cleanTrackQuery 清理标题标签并提取歌名与歌手")
    func cleanTrackQueryExtraction() {
        let q1 = LyricsService.cleanTrackQuery(rawTitle: "【官方MV】周杰伦《晴天》4K Hi-Res", rawAuthor: "杰威尔音乐")
        #expect(q1.track == "晴天")
        #expect(q1.artist == "杰威尔音乐")

        let q2 = LyricsService.cleanTrackQuery(rawTitle: "YOASOBI - 夜に駆ける (Official Music Video) [4K]", rawAuthor: "YOASOBI - Topic")
        #expect(q2.track == "夜に駆ける")
        #expect(q2.artist == "YOASOBI")
    }
}
