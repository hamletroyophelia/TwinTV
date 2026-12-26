import Foundation
import JavaScriptCore
import Testing
@testable import TwinTV

/// Execute the actual wrapper against a fake *public* IFrame Player API, without network or WebKit login data.
@MainActor @Suite struct YouTubeTimerTests {
    private func wrapper() throws -> JSContext {
        let context = try #require(JSContext())
        context.exceptionHandler = { _, error in Issue.record("\(error?.toString() ?? "JavaScript error")") }
        context.evaluateScript("""
            var reports=[], intervals={}, counter=0, handlers={}, state=5, seconds=0, pauses=0;
            var document={hidden:false,addEventListener:function(n,f){handlers[n]=f;}};
            var window={webkit:{messageHandlers:{twinTV:{postMessage:function(m){reports.push(m)}}}},
                        addEventListener:document.addEventListener};
            function setInterval(f,ms){ const id=++counter;intervals[id]={f:f,ms:ms};return id; }
            function clearInterval(i){delete intervals[i];}
            var options={},videoId='abcdefghijk',sessionId='one',events;
            var YT={Player:function(id,config){
              events=config.events;
              this.getPlayerState=()=>state;this.getCurrentTime=()=>seconds;this.getDuration=()=>240;
              this.getVolume=()=>52;this.isMuted=()=>false;this.getPlaybackRate=()=>1;
              this.pauseVideo=()=>pauses++;
            }};
            \(YouTubeFrame.script)
            onYouTubeIframeAPIReady();
            events.onReady();
            """)
        return context
    }

    @Test func onlyOneTimerAndNoneWhenPaused() throws {
        let js = try wrapper()
        js.evaluateScript("state=1;events.onStateChange({data:1});events.onStateChange({data:1});events.onStateChange({data:3})")
        #expect(js.evaluateScript("Object.keys(intervals).length").toInt32() == 1)
        #expect(js.evaluateScript("Object.values(intervals)[0].ms").toInt32() >= 500)
        js.evaluateScript("state=2;events.onStateChange({data:2})")
        #expect(js.evaluateScript("Object.keys(intervals).length").toInt32() == 0)
    }

    @Test func repeatedSnapshotsAreSuppressed() throws {
        let js = try wrapper()
        js.evaluateScript("reports=[];seconds=12;tick(false);tick(false);seconds=19;tick(false)")
        #expect(js.evaluateScript("reports.length").toInt32() == 2)
        #expect(js.evaluateScript("reports[1].time").toInt32() == 19)
        #expect(js.evaluateScript("reports[1].session").toString() == "one")
        #expect(js.evaluateScript("reports[1].volume").toInt32() == 52)
    }

    @Test func iframeStaysVisibleAndUnmodified() throws {
        let html = try #require(YouTubeFrame.html(id: "abcdefghijk", start: 42, nonce: "sample", language: "en", captions: true))
        #expect(html.contains("https://www.youtube.com/iframe_api"))
        #expect(html.contains("controls:1") && html.contains("start:42") && html.contains("cc_load_policy:1"))
        #expect(html.contains(YouTubeFrame.origin))
        #expect(!html.contains("pointer-events") && !html.contains("document.querySelector") && !html.contains("display:none"))
        #expect(YouTubeFrame.html(id: "';bad", start: 0, nonce: "session", language: "en", captions: false) == nil)
        #expect(YouTubeFrame.html(id: "abcdefghijk", start: .nan, nonce: "s", language: "en", captions: false) == nil)
    }

    @Test func hiddenPlayerPausesAndPageExitCancelsTimer() throws {
        let js = try wrapper()
        js.evaluateScript("state=1;events.onStateChange({data:1});document.hidden=true;handlers.visibilitychange()")
        #expect(js.evaluateScript("pauses").toInt32() == 1)
        js.evaluateScript("events.onError({data:150});events.onAutoplayBlocked();handlers.pagehide()")
        #expect(js.evaluateScript("Object.keys(intervals).length").toInt32() == 0)
        #expect(js.evaluateScript("reports.some(m=>m.code===150)").toBool())
        #expect(js.evaluateScript("reports.some(m=>m.type==='blocked')").toBool())
    }

    @Test func windowHandoffResumesOnceAndRespectsPause() {
        var transfer = YouTubeWindowTransfer()
        transfer.begin(playing: true, pendingPause: false)
        transfer.begin(playing: false, pendingPause: false)
        let afterMove = transfer.finish(visible: true, ownsPlayback: true, playing: false)
        #expect(afterMove)
        let consumed = transfer.finish(visible: true, ownsPlayback: true, playing: false)
        #expect(!consumed)
        transfer.begin(playing: true, pendingPause: true)
        let pauseRequested = transfer.finish(visible: true, ownsPlayback: true, playing: false)
        #expect(!pauseRequested)
        transfer.begin(playing: true, pendingPause: false)
        transfer.cancel()
        let cancelled = transfer.finish(visible: true, ownsPlayback: true, playing: false)
        #expect(!cancelled)
        transfer.begin(playing: true, pendingPause: false)
        let hidden = transfer.finish(visible: false, ownsPlayback: true, playing: false)
        #expect(!hidden)
        transfer.begin(playing: true, pendingPause: false)
        let superseded = transfer.finish(visible: true, ownsPlayback: false, playing: false)
        #expect(!superseded)
    }

    @Test func delayedVisibilityRetainsOnlyRecentTransferIntent() {
        let now = ContinuousClock.now
        var transfer = YouTubeWindowTransfer()
        transfer.begin(playing: true, pendingPause: false, now: now)
        let hidden = transfer.finish(visible: false, ownsPlayback: true, playing: false, now: now)
        let active = transfer.finish(visible: true, ownsPlayback: true, playing: false, now: now.advanced(by: .seconds(1)))
        #expect(!hidden && active)
        transfer.begin(playing: true, pendingPause: false, now: now)
        let expired = transfer.finish(visible: true, ownsPlayback: true, playing: false, now: now.advanced(by: .seconds(11)))
        #expect(!expired)
    }

    @Test func onlyExplicitWebLinksCanLeaveEmbed() {
        #expect(YouTubePlayerController.canOpenLink(URL(string: "https://youtube.com/")!))
        for value in ["file:///tmp/doc", "javascript:alert(0)", "twintv://open", "https://user:pw@example.org"] {
            #expect(!YouTubePlayerController.canOpenLink(URL(string: value)!))
        }
    }
}
