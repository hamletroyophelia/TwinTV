import Foundation
import Observation

/// YouTube 播放页的统一数据模型（对应 B 站的 `VideoDetailModel` + `CommentsModel`）：
/// 集中管理视频详情、评论分页、频道视频分页、点赞/订阅乐观更新以及在途任务取消，
/// 避免 View 层直接散落调用 `YouTubeAPI` 或用 `try?` 吞掉错误。
@MainActor
@Observable
final class YouTubePlayerModel {
    struct Service: Sendable {
        var watchInfo: @Sendable (String) async throws -> YouTubeWatchInfo
        var comments: @Sendable (String) async throws -> (comments: [YouTubeComment], next: String?, count: String)
        var channelVideos: @Sendable (_ channelID: String, _ params: String?, _ continuation: String?) async throws -> YouTubePage
        var setLike: @Sendable (String, Bool) async throws -> Void
        var setSubscribed: @Sendable (String, Bool) async throws -> Void

        static let live = Service(
            watchInfo: { try await YouTubeAPI.watchInfo($0) },
            comments: { try await YouTubeAPI.comments(continuation: $0) },
            channelVideos: { try await YouTubeAPI.browse($0, params: $1, continuation: $2) },
            setLike: { try await YouTubeAPI.setLike(videoID: $0, like: $1) },
            setSubscribed: { try await YouTubeAPI.setSubscribed(channelID: $0, subscribe: $1) }
        )
    }

    private(set) var videoID = ""
    private(set) var info: YouTubeWatchInfo?
    private(set) var loadingInfo = false
    private(set) var infoError: String?

    private(set) var comments: [YouTubeComment] = []
    private(set) var commentsNext: String?
    private(set) var commentCount = ""
    private(set) var loadingComments = false
    private(set) var commentsError: String?

    private(set) var channelVideos: [YouTubeVideo] = []
    private(set) var channelNext: String?
    private(set) var loadingChannel = false
    private(set) var channelError: String?

    private(set) var isLiked = false
    private(set) var isSubscribed = false
    private(set) var likingInFlight = false
    private(set) var subscribingInFlight = false

    @ObservationIgnored private let service: Service
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var infoTask: Task<Void, Never>?
    @ObservationIgnored private var commentsTask: Task<Void, Never>?
    @ObservationIgnored private var channelTask: Task<Void, Never>?

    init(service: Service = .live) {
        self.service = service
    }

    /// 切换到新视频：立即取消所有旧请求、重置状态并拉取详情。
    func load(videoID: String, onLoaded: (@MainActor (YouTubeWatchInfo) -> Void)? = nil) {
        cancelAll()
        self.videoID = videoID
        info = nil
        infoError = nil
        comments = []
        commentsNext = nil
        commentCount = ""
        commentsError = nil
        channelVideos = []
        channelNext = nil
        channelError = nil
        isLiked = false
        isSubscribed = false

        guard YouTubeAPI.isValidVideoID(videoID) else {
            infoError = "无效的 YouTube 视频编号"
            return
        }

        generation &+= 1
        let gen = generation
        loadingInfo = true
        let svc = service
        infoTask = Task { [weak self] in
            defer {
                if let self, self.generation == gen { self.loadingInfo = false }
            }
            do {
                let fetched = try await svc.watchInfo(videoID)
                guard !Task.isCancelled, let self, self.generation == gen else { return }
                self.info = fetched
                self.infoError = nil
                self.isLiked = fetched.isLiked
                self.isSubscribed = fetched.isSubscribed
                self.commentsNext = fetched.commentsToken
                onLoaded?(fetched)
                if fetched.liveChatToken == nil {
                    self.loadMoreComments()
                }
            } catch {
                guard !error.isCancellation, let self, self.generation == gen else { return }
                self.infoError = error.twinUserMessage
            }
        }
    }

    func retryInfo(onLoaded: (@MainActor (YouTubeWatchInfo) -> Void)? = nil) {
        guard !videoID.isEmpty else { return }
        load(videoID: videoID, onLoaded: onLoaded)
    }

    func loadMoreComments() {
        guard !loadingComments, let token = commentsNext else { return }
        let gen = generation
        loadingComments = true
        commentsError = nil
        let svc = service
        commentsTask?.cancel()
        commentsTask = Task { [weak self] in
            defer {
                if let self, self.generation == gen { self.loadingComments = false }
            }
            do {
                let page = try await svc.comments(token)
                guard !Task.isCancelled, let self, self.generation == gen else { return }
                let existing = Set(self.comments.map(\.id))
                self.comments.append(contentsOf: page.comments.filter { !existing.contains($0.id) })
                self.commentsNext = page.next == token ? nil : page.next
                if !page.count.isEmpty { self.commentCount = page.count }
            } catch {
                guard !error.isCancellation, let self, self.generation == gen else { return }
                self.commentsError = error.twinUserMessage
            }
        }
    }

    func loadMoreChannel() {
        guard !loadingChannel, let channelID = info?.channelID, !channelID.isEmpty else { return }
        if !channelVideos.isEmpty, channelNext == nil { return }
        let gen = generation
        let nextToken = channelNext
        loadingChannel = true
        channelError = nil
        let svc = service
        channelTask?.cancel()
        channelTask = Task { [weak self] in
            defer {
                if let self, self.generation == gen { self.loadingChannel = false }
            }
            do {
                let page = try await svc.channelVideos(
                    channelID,
                    nextToken == nil ? YouTubeAPI.channelVideosParams : nil,
                    nextToken
                )
                guard !Task.isCancelled, let self, self.generation == gen else { return }
                let existing = Set(self.channelVideos.map(\.id))
                self.channelVideos.append(contentsOf: page.videos.filter { !existing.contains($0.id) })
                self.channelNext = page.continuation
            } catch {
                guard !error.isCancellation, let self, self.generation == gen else { return }
                self.channelError = error.twinUserMessage
            }
        }
    }

    /// 右键菜单和频道页也能修改本机列表，播放页需要反映这些变更。
    func syncLocalLists(_ library: YouTubeLibrary) {
        if !likingInFlight { isLiked = library.contains(videoID, in: .star) }
        if !subscribingInFlight, let channel = info?.channelID {
            isSubscribed = library.contains(channel, in: .channels)
        }
    }

    /// 乐观更新本机收藏状态；返回向用户展示的提示文案（失败时自动回滚）。
    func toggleLike() async -> (message: String, isError: Bool)? {
        guard !likingInFlight, !videoID.isEmpty else { return nil }
        let scope = YouTubeAccount.shared.scope
        let next = !isLiked
        let gen = generation
        let id = videoID
        isLiked = next
        likingInFlight = true
        defer { likingInFlight = false }
        do {
            try await service.setLike(id, next)
            guard generation == gen, YouTubeAccount.shared.scope == scope else { return nil }
            InterestStore.shared.markInteraction(.youtube, id: id, liked: next, scope: scope)
            return (next ? "已加入本机收藏" : "已移出本机收藏", false)
        } catch {
            if generation == gen { isLiked = !next }
            guard !error.isCancellation else { return nil }
            return (error.twinUserMessage, true)
        }
    }

    /// 乐观更新订阅状态；返回向用户展示的提示文案（失败时自动回滚）。
    func toggleSubscribe() async -> (message: String, isError: Bool)? {
        guard !subscribingInFlight, let channelID = info?.channelID, !channelID.isEmpty else { return nil }
        let next = !isSubscribed
        let gen = generation
        isSubscribed = next
        subscribingInFlight = true
        defer { subscribingInFlight = false }
        do {
            try await service.setSubscribed(channelID, next)
            guard generation == gen else { return nil }
            return (next ? "已在本机关注频道" : "已取消本机关注", false)
        } catch {
            if generation == gen { isSubscribed = !next }
            guard !error.isCancellation else { return nil }
            return (error.twinUserMessage, true)
        }
    }

    func cancelAll() {
        generation &+= 1
        infoTask?.cancel()
        infoTask = nil
        commentsTask?.cancel()
        commentsTask = nil
        channelTask?.cancel()
        channelTask = nil
        loadingInfo = false
        loadingComments = false
        loadingChannel = false
    }
}
