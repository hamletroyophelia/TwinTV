import Foundation

/// Only the app-owned wrapper exchanges messages with Swift. The cross-origin iframe
/// is created and controlled exclusively by the documented YouTube IFrame Player API.
enum YouTubeFrame {
    static var origin: String { "https://" + (Bundle.main.bundleIdentifier ?? "com.wiliwili.mac").lowercased() }

    static func html(id: String, start: Double, nonce: String, language: String, captions: Bool) -> String? {
        guard YouTubeAPI.isValidVideoID(id), start.isFinite, (0...604800).contains(start),
              nonce.count <= 64, nonce.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        let lang = ["zh-CN", "zh-TW", "ja", "en"].contains(language) ? language : "zh-CN"
        return """
        <!doctype html>
        <html lang="\(lang)"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#player{width:100%;height:100%;margin:0;padding:0;border:0;background:#000}iframe{display:block}</style>
        </head><body>
        <div id="player"></div>
        <script>
        const videoId = '\(id)', sessionId = '\(nonce)';
        const options = {origin:'\(origin)',controls:1,playsinline:1,enablejsapi:1,hl:'\(lang)',start:\(Int(start))\(captions ? ",cc_load_policy:1" : "")};
        \(script)
        </script>
        <script src="https://www.youtube.com/iframe_api" onerror="send('error',{code:-2})"></script>
        </body></html>
        """
    }

    static let script = """
    let player, timer, last, ready = false;
    function send(type, values) {
      window.webkit.messageHandlers.twinTV.postMessage(Object.assign({type:type,session:sessionId},values));
    }
    function tick(force) {
      if (!ready) return;
      const info = {state:player.getPlayerState(),time:player.getCurrentTime(),duration:player.getDuration(),
                    volume:player.getVolume(),muted:player.isMuted(),rate:player.getPlaybackRate()};
      const snapshot = JSON.stringify(info);
      if (!force && snapshot === last) return;
      last = snapshot;
      send('tick',info);
    }
    function update(event) {
      if (!ready) return;
      tick(true);
      if (event.data === 1 || event.data === 3) {
        if (timer == null) timer = setInterval(function(){ tick(false); }, 750);
      } else if (timer != null) {
        clearInterval(timer);
        timer = null;
      }
    }
    function onYouTubeIframeAPIReady() {
      player = new YT.Player('player',{
        height:'100%',width:'100%',videoId:videoId,playerVars:options,
        events:{
          onReady:function(){ready=true;send('ready',{});tick(true);},
          onStateChange:update,
          onPlaybackRateChange:function(){tick(true);},
          onAutoplayBlocked:function(){send('blocked',{});},
          onError:function(e){send('error',{code:e.data});}
        }
      });
    }
    document.addEventListener('visibilitychange', function(){
      if (document.hidden && ready) player.pauseVideo();
    });
    window.addEventListener('pagehide', function(){
      if (timer != null) clearInterval(timer);
      timer = null;
      ready = false;
    });
    """
}
