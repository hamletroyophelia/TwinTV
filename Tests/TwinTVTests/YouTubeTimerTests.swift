import Foundation
import JavaScriptCore
import Testing
@testable import TwinTV

/// 在 JavaScriptCore 里跑真实的两段脚本（外层页面取样 + 嵌入框架桥接），用假的 DOM / 播放器 / messageHandler，
/// 检查整个播放器只剩一个定时器，并且外层页面仍能随桥接的节拍回传音量、后备进度与字幕。
@MainActor
@Suite struct YouTubeTimerTests {
    /// 两个框架共用的计时器桩：记录每次 setInterval / setTimeout。
    nonisolated private static let timerStubs = """
        var __timers = [];
        function setInterval(fn, ms){ __timers.push({fn: fn, ms: ms, kind: 'interval'}); return __timers.length; }
        function setTimeout(fn, ms){ __timers.push({fn: fn, ms: ms, kind: 'timeout'}); return __timers.length; }
        var window = this;
        """

    @MainActor final class Harness {
        let page = JSContext()!
        let bridge = JSContext()!

        init(bridgeHasPlayer: Bool = true) {
            for ctx in [page, bridge] {
                ctx.exceptionHandler = { _, e in Issue.record("JS exception: \(e?.toString() ?? "?")") }
                ctx.evaluateScript(YouTubeTimerTests.timerStubs)
            }
            page.evaluateScript("""
                var __posts = [], __listeners = [];
                window.addEventListener = function(type, fn){ if (type === 'message') __listeners.push(fn); };
                function post(m){ __posts.push(JSON.parse(JSON.stringify(m))); }
                var player = {
                  vol: 80, muted: false,
                  getCurrentTime: function(){ return 12; }, getDuration: function(){ return 300; },
                  getPlaybackRate: function(){ return 1; }, isMuted: function(){ return this.muted; },
                  getVolume: function(){ return this.vol; }, getPlayerState: function(){ return 1; },
                  getOption: function(mod, name){
                    return name === 'tracklist' ? [{languageCode: 'en', displayName: 'English'}] : {languageCode: 'en'};
                  }
                };
                function __deliver(json, origin){
                  var ev = {data: JSON.parse(json), origin: origin};
                  __listeners.forEach(function(fn){ fn(ev); });
                }
                """)
            page.evaluateScript(YouTubePlayerController.pagePollScript)
            bridge.evaluateScript("""
                var __outbox = [], __bridgePosts = [];
                window.top = {};
                window.parent = { postMessage: function(m, o){ __outbox.push(JSON.stringify(m)); } };
                window.webkit = { messageHandlers: { ytb: { postMessage: function(m){ __bridgePosts.push(m); } } } };
                var location = { hostname: 'www.youtube.com', pathname: '/embed/abc' };
                var __mp = \(bridgeHasPlayer ? """
                {
                  classList: { contains: function(){ return false; } },
                  getPlayerState: function(){ return 1; }, getCurrentTime: function(){ return __now; },
                  getDuration: function(){ return 300; }, getPlaybackRate: function(){ return 1; },
                  getAvailableQualityData: function(){ return []; }, getAvailableQualityLevels: function(){ return []; },
                  getPlaybackQuality: function(){ return 'hd1080'; }
                }
                """ : "null");
                var __now = 0;
                var document = {
                  documentElement: {}, head: { appendChild: function(){} },
                  createElement: function(){ return {}; }, addEventListener: function(){},
                  getElementById: function(){ return __mp; }, querySelector: function(){ return null; }
                };
                """)
            bridge.evaluateScript(YouTubePlayerController.bridgeScript)
        }

        func timers(_ ctx: JSContext) -> [(kind: String, ms: Int)] {
            let n = Int(ctx.evaluateScript("__timers.length").toInt32())
            return (0..<n).map { i in
                (ctx.evaluateScript("__timers[\(i)].kind").toString(), Int(ctx.evaluateScript("__timers[\(i)].ms").toInt32()))
            }
        }

        /// 走 n 拍桥接定时器，把它发给外层页面的消息原样投递过去。
        func beat(_ n: Int, origin: String = "https://www.youtube.com") {
            for _ in 0..<n {
                bridge.evaluateScript("__now += 0.25; __timers[0].fn();")
                let out = bridge.evaluateScript("__outbox.splice(0)").toArray() as? [String] ?? []
                for json in out {
                    page.objectForKeyedSubscript("__deliver").call(withArguments: [json, origin])
                }
            }
        }

        var pagePosts: [[String: Any]] { page.evaluateScript("__posts").toArray() as? [[String: Any]] ?? [] }
        func types(_ posts: [[String: Any]]) -> [String] { posts.compactMap { $0["type"] as? String } }
    }

    @Test func onlyOneTimerInWholePlayer() {
        let h = Harness()
        #expect(h.timers(h.page).isEmpty)
        let bridgeTimers = h.timers(h.bridge)
        #expect(bridgeTimers.count == 1)
        #expect(bridgeTimers.first?.kind == "interval")
        #expect(bridgeTimers.first?.ms == 250)
        // 源码里也只剩一处 setInterval（外层页面的 HTML 是拼出来的，这里一并守住）。
        let source = try? String(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Sources/TwinTV/UI/YouTubeEmbedPlayer.swift"),
            encoding: .utf8)
        #expect(source?.components(separatedBy: "setInterval(").count == 2)
    }

    @Test func pagePollsOnBridgePulseAndDedupes() {
        let h = Harness()
        // 每两拍（500ms）叫一次外层页面。
        h.beat(1)
        #expect(h.pagePosts.isEmpty)
        h.beat(1)
        #expect(h.types(h.pagePosts) == ["tick", "cc"])
        // 内容没变：不再发。字幕每 3 次脉冲（1.5 秒）查一次，结果没变也不发。
        h.beat(8)
        #expect(h.types(h.pagePosts) == ["tick", "cc"])
        // 音量变了：下一次脉冲就发出来。
        h.page.evaluateScript("player.vol = 40")
        h.beat(2)
        let last = h.pagePosts.last
        #expect(last?["type"] as? String == "tick")
        #expect((last?["v"] as? NSNumber)?.intValue == 40)
        #expect(h.pagePosts.count == 3)
        // 桥接自己照常每拍取样回传。
        #expect(h.bridge.evaluateScript("__bridgePosts.length").toInt32() > 0)
    }

    @Test func ignoresPulsesFromOtherOrigins() {
        let h = Harness()
        h.beat(2, origin: "https://evil.example")
        #expect(h.pagePosts.isEmpty)
        h.beat(2, origin: "https://www.youtube-nocookie.com")
        #expect(h.types(h.pagePosts) == ["tick", "cc"])
    }

    /// 嵌入页结构变了、桥接取不到播放器时，外层页面的后备进度仍随节拍工作。
    @Test func fallbackStillWorksWithoutBridgePlayer() {
        let h = Harness(bridgeHasPlayer: false)
        h.beat(2)
        #expect(h.types(h.pagePosts) == ["tick", "cc"])
        #expect(h.bridge.evaluateScript("__bridgePosts.length").toInt32() == 0)
    }
}
