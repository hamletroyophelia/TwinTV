import Foundation

/// A cursor is a value snapshot. Scrolling the grid and filling a queue never advance
/// each other's token, and a failed page may be retried with the identical request.
struct PlaylistCursor: Sendable {
    struct Page: Sendable {
        let cards: [VideoCardItem]
        let next: String?
    }

    typealias Loader = @Sendable (_ page: Int, _ token: String?, _ refresh: Bool) async throws -> Page
    private let loader: Loader
    private(set) var page = 1
    private(set) var token: String?
    private var seen = Set<String>()

    init(loader: @escaping Loader) { self.loader = loader }

    func fetch(refresh: Bool = false) async throws -> (cards: [VideoCardItem], next: PlaylistCursor?) {
        var cursor = self
        while true {
            try Task.checkCancellation()
            let result = try await loader(cursor.page, cursor.token, refresh)
            try Task.checkCancellation()
            let cards = result.cards.filter { !$0.isAd && PlayQueueItem(card: $0) != nil }
            guard let token = result.next, !token.isEmpty else { return (cards, nil) }
            guard cursor.seen.insert(token).inserted else {
                throw BiliError(message: "平台返回了重复的播单页，请刷新播单。", code: -1)
            }
            cursor.page += 1
            cursor.token = token
            if !cards.isEmpty { return (cards, cursor) }
            // A whole page can consist of unavailable or deleted entries.
        }
    }

    @MainActor static func bilibili(_ playlist: SpacePlaylist) -> PlaylistCursor {
        let session = AccountModel.shared.sessionVersion
        return PlaylistCursor { page, _, refresh in
            guard await AccountModel.shared.sessionVersion == session else { throw CancellationError() }
            let result = try await BiliAPI.getSpacePlaylistArchives(playlist: playlist, page: page, bypassCache: refresh)
            guard await AccountModel.shared.sessionVersion == session else { throw CancellationError() }
            let cards = result.items.filter { !$0.bvid.isEmpty }.enumerated().map {
                VideoCardItem(playlistArchive: $0.element, index: page * 1000 + $0.offset)
            }
            return Page(cards: cards, next: result.hasNext && !result.items.isEmpty ? String(page + 1) : nil)
        }
    }

    @MainActor static func youtube(_ id: String) -> PlaylistCursor {
        let session = YouTubeAccount.shared.sessionVersion
        return PlaylistCursor { page, token, _ in
            guard await YouTubeAccount.shared.sessionVersion == session else { throw CancellationError() }
            let result = try await YouTubeAPI.playlistVideos(id, continuation: token)
            guard await YouTubeAccount.shared.sessionVersion == session else { throw CancellationError() }
            let cards = result.videos.enumerated().map { index, video in
                var card = VideoCardItem(youtube: video)
                card.id = "playlist-\(page)-\(index)-\(video.id)"
                return card
            }
            return Page(cards: cards, next: result.continuation)
        }
    }
}
