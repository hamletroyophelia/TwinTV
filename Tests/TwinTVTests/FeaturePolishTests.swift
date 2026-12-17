import AVFoundation
import Foundation
import Testing
@testable import TwinTV

@Suite("画面比例与卡片分享链接")
struct FeaturePolishTests {
    @Test("VideoGravityMode 正确映射到 AVLayerVideoGravity 且默认值为适应")
    func videoGravityModeMapping() {
        #expect(PlayerPreferences.VideoGravityMode.aspect.gravity == .resizeAspect)
        #expect(PlayerPreferences.VideoGravityMode.fill.gravity == .resizeAspectFill)
        #expect(PlayerPreferences.VideoGravityMode.stretch.gravity == .resize)

        let key = PlayerPreferences.videoGravityKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(PlayerPreferences.videoGravityMode == .aspect)
        #expect(PlayerPreferences.videoGravity == .resizeAspect)

        UserDefaults.standard.set("fill", forKey: key)
        #expect(PlayerPreferences.videoGravity == .resizeAspectFill)
    }

    @Test("VideoCardItem.Target.shareURL 生成标准链接且可被 LinkRouter 反向解析")
    func targetShareURLRoundTrip() {
        let targets: [VideoCardItem.Target] = [
            .video(bvid: "BV1xx411c7mD"),
            .season(id: 28228, epID: nil),
            .live(roomID: 7777),
            .youtube(id: "dQw4w9WgXcQ"),
        ]
        for target in targets {
            let url = target.shareURL
            #expect(url != nil)
            #expect(LinkRouter.parse(url!)?.target == target)
        }
        #expect(VideoCardItem.Target.season(id: 28228, epID: 12345).shareURL == "https://www.bilibili.com/bangumi/play/ep12345")
        #expect(VideoCardItem.Target.none.shareURL == nil)
    }
}
