import Foundation
import Testing
@testable import TwinTV

@Suite("前后端通信与错误归一化")
@MainActor
struct CommunicationAndUITests {
    @Test("Error.isCancellation 与 twinUserMessage 正确识别取消与友好网络错误")
    func errorNormalization() {
        #expect(CancellationError().isCancellation)
        #expect(URLError(.cancelled).isCancellation)
        #expect(!URLError(.timedOut).isCancellation)
        #expect(!BiliError(message: "未登录", code: -101).isCancellation)

        #expect(BiliError(message: "未登录", code: -101).twinUserMessage == "未登录")
        #expect(URLError(.notConnectedToInternet).twinUserMessage.contains("无网络连接"))
        #expect(URLError(.timedOut).twinUserMessage.contains("超时"))
    }

    private func waitUntil(timeoutMs: Int = 1000, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("YouTubePlayerModel 加载详情失败时暴露错误而非永久骨架屏")
    func youtubeModelSurfacesWatchInfoError() async {
        let service = YouTubePlayerModel.Service(
            watchInfo: { _ in throw URLError(.timedOut) },
            comments: { _ in ([], nil, "") },
            channelVideos: { _, _, _ in YouTubePage(videos: [], continuation: nil, notice: nil) },
            setLike: { _, _ in },
            setSubscribed: { _, _ in }
        )
        let model = YouTubePlayerModel(service: service)
        model.load(videoID: "dQw4w9WgXcQ")
        await waitUntil { !model.loadingInfo }

        #expect(model.info == nil)
        #expect(model.loadingInfo == false)
        #expect(model.infoError?.contains("超时") == true)
    }

    @Test("YouTubePlayerModel 点赞与订阅失败时自动回滚乐观状态")
    func youtubeModelOptimisticRollbackOnFailure() async {
        var watch = YouTubeWatchInfo()
        watch.title = "Demo"
        watch.channelID = "UC12345"
        watch.isLiked = false
        watch.isSubscribed = false

        let watchInfo = watch
        let service = YouTubePlayerModel.Service(
            watchInfo: { _ in watchInfo },
            comments: { _ in ([], nil, "") },
            channelVideos: { _, _, _ in YouTubePage(videos: [], continuation: nil, notice: nil) },
            setLike: { _, _ in throw BiliError(message: "请先在设置里登录 YouTube 账号", code: -1) },
            setSubscribed: { _, _ in throw BiliError(message: "请先在设置里登录 YouTube 账号", code: -1) }
        )
        let model = YouTubePlayerModel(service: service)
        model.load(videoID: "dQw4w9WgXcQ")
        await waitUntil { model.info != nil }

        let likeRes = await model.toggleLike()
        #expect(likeRes?.isError == true)
        #expect(model.isLiked == false)

        let subRes = await model.toggleSubscribe()
        #expect(subRes?.isError == true)
        #expect(model.isSubscribed == false)
    }

    @Test("YouTubePlayerModel 切视频时取消旧请求并丢弃过期返回")
    func youtubeModelCancelsStaleLoadOnSwitch() async {
        let service = YouTubePlayerModel.Service(
            watchInfo: { id in
                if id == "aaaaaaaaaaa" {
                    try await Task.sleep(for: .milliseconds(120))
                }
                var info = YouTubeWatchInfo()
                info.title = "Title-\(id)"
                return info
            },
            comments: { _ in ([], nil, "") },
            channelVideos: { _, _, _ in YouTubePage(videos: [], continuation: nil, notice: nil) },
            setLike: { _, _ in },
            setSubscribed: { _, _ in }
        )
        let model = YouTubePlayerModel(service: service)
        model.load(videoID: "aaaaaaaaaaa")
        model.load(videoID: "bbbbbbbbbbb")
        await waitUntil { model.info?.title == "Title-bbbbbbbbbbb" }
        try? await Task.sleep(for: .milliseconds(140))

        #expect(model.videoID == "bbbbbbbbbbb")
        #expect(model.info?.title == "Title-bbbbbbbbbbb")
    }
}
