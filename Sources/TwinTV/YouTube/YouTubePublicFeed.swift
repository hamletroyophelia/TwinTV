import Foundation

/// Public channel feeds do not need an API project. Keep results in memory briefly,
/// share simultaneous loads from a channel header and its grid, and never cache errors.
actor YouTubePublicFeed {
    static let shared = YouTubePublicFeed()
    struct Channel: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
    }

    static let featured: [Channel] = [
        Channel(id: "UC2cRwTuSWxxEtrRnT4lrlQA", title: "影视飓风"),
        Channel(id: "UCLA_DiR1FfKNvjuUpBHmylQ", title: "NASA"),
        Channel(id: "UCBJycsmduvYEL83R_U4JriQ", title: "Marques Brownlee"),
        Channel(id: "UCsooa4yRKGN_zEE8iknghZA", title: "TED-Ed")
    ]

    struct Feed: Sendable {
        var name = ""
        var videos: [YouTubeVideo] = []
    }

    private var cache: [String: (expires: Date, feed: Feed)] = [:]
    private var loading: [String: Task<Feed, Error>] = [:]
    private let session: URLSession

    init(session: URLSession = NetClient.api) { self.session = session }

    func lookup(_ id: String) -> YouTubeVideo? {
        for (_, value) in cache where value.expires > Date() {
            if let video = value.feed.videos.first(where: { $0.id == id }) { return video }
        }
        return nil
    }

    func channel(_ id: String, refresh: Bool = false) async throws -> Feed {
        guard YouTubeAPI.isChannelID(id),
              let url = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(id)")
        else { throw BiliError(message: "请使用有效的 YouTube 频道 ID。", code: -1) }
        if !refresh, let entry = cache[id], entry.expires > Date() { return entry.feed }
        if let pending = loading[id] { return try await pending.value }
        let task = Task { [session] in
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("application/atom+xml, application/xml", forHTTPHeaderField: "Accept")
            let (data, response) = try await NetClient.response(request, on: session, retry: .init(maxRetries: 1, maxRetryAfter: 2))
            guard response.statusCode == 200 else {
                throw BiliError(message: "无法获取公开频道（\(response.statusCode)）。请稍后重试。", code: response.statusCode)
            }
            return try YouTubeAtomParser.parse(data, channel: id)
        }
        loading[id] = task
        defer { loading[id] = nil }
        let feed = try await task.value
        if cache.count >= 64, let expired = cache.min(by: { $0.value.expires < $1.value.expires })?.key {
            cache.removeValue(forKey: expired)
        }
        cache[id] = (Date().addingTimeInterval(300), feed)
        return feed
    }

    /// Two concurrent reads at most. A temporary failure of one channel must not discard the others.
    func recent(_ ids: [String], refresh: Bool = false, next: String? = nil) async throws -> YouTubePage {
        var seen = Set<String>()
        let ids = ids.filter { YouTubeAPI.isChannelID($0) && seen.insert($0).inserted }
        var videos: [YouTubeVideo] = []
        var failures = 0
        try Task.checkCancellation()
        await withTaskGroup(of: Feed?.self) { group in
            var remaining = ids.makeIterator()
            for _ in 0..<2 {
                guard let id = remaining.next() else { break }
                group.addTask { try? await self.channel(id, refresh: refresh) }
            }
            for await result in group {
                if Task.isCancelled { group.cancelAll(); break }
                if let result { videos.append(contentsOf: result.videos) }
                else { failures += 1 }
                if let id = remaining.next() {
                    group.addTask { try? await self.channel(id, refresh: refresh) }
                }
            }
        }
        try Task.checkCancellation()
        guard failures < ids.count || ids.isEmpty || next != nil else {
            throw BiliError(message: "暂时无法读取 YouTube 公开频道。请检查网络后重试，也可以直接粘贴视频链接。", code: -1)
        }
        var distinct = Set<String>()
        let results = videos.sorted { ($0.published, $0.id) > ($1.published, $1.id) }
            .filter { distinct.insert($0.id).inserted }
        return YouTubePage(videos: results, continuation: next,
                           notice: failures == 0 ? nil : "部分频道暂时无法读取，已显示其余频道的内容。")
    }

    static func oEmbed(_ id: String) async throws -> YouTubeVideo {
        guard YouTubeAPI.isValidVideoID(id) else { throw URLError(.badURL) }
        struct Metadata: Decodable {
            let title, author_name: String
            let thumbnail_url, author_url: String?
        }
        var components = URLComponents(string: "https://www.youtube.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { throw URLError(.badURL) }
        let (data, response) = try await NetClient.response(URLRequest(url: url, timeoutInterval: 8), retry: .init(maxRetries: 1))
        guard response.statusCode == 200, let metadata = try? JSONDecoder().decode(Metadata.self, from: data) else {
            throw BiliError(message: "无法读取视频资料。部分视频仅支持在 YouTube 观看。", code: response.statusCode)
        }
        let channel = metadata.author_url.flatMap { URL(string: $0)?.lastPathComponent } ?? ""
        return YouTubeVideo(id: id, title: metadata.title, channel: metadata.author_name,
                            channelID: YouTubeAPI.isChannelID(channel) ? channel : "", thumbnail: metadata.thumbnail_url ?? "")
    }
}

private final class YouTubeAtomParser: NSObject, XMLParserDelegate {
    private var feed = YouTubePublicFeed.Feed()
    private var entry: YouTubeVideo?
    private var text = ""
    private var seen: Set<String> = []
    private var channel = ""
    private var root = false

    static func parse(_ data: Data, channel: String) throws -> YouTubePublicFeed.Feed {
        guard data.count <= 2 * 1024 * 1024, data.range(of: Data("<!DOCTYPE".utf8)) == nil else {
            throw BiliError(message: "公开频道文件格式无效。", code: -1)
        }
        let delegate = YouTubeAtomParser()
        delegate.channel = channel
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.root, !delegate.feed.name.isEmpty else {
            throw BiliError(message: "暂时无法读取公开频道，请稍后重试。", code: -1)
        }
        return delegate.feed
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "feed": root = true
        case "entry": entry = YouTubeVideo(channelID: channel)
        case "media:thumbnail":
            if let raw = attributeDict["url"], let url = URL(string: raw), url.scheme == "https",
               url.host?.hasSuffix(".ytimg.com") == true { entry?.thumbnail = raw }
        case "media:statistics": entry?.views = YouTubeDataClient.count(attributeDict["views"])
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.utf8.count < 4096 { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "yt:videoId": entry?.id = value
        case "yt:channelId": entry?.channelID = value
        case "title":
            if entry != nil { entry?.title = value } else { feed.name = value }
        case "name": entry?.channel = value
        case "published": entry?.published = String(value.prefix(10))
        case "entry":
            if var video = entry, video.channelID == channel, !video.title.isEmpty,
               YouTubeAPI.isValidVideoID(video.id), seen.insert(video.id).inserted {
                if video.channel.isEmpty { video.channel = feed.name }
                feed.videos.append(video)
            }
            entry = nil
        default: break
        }
        text = ""
    }
}

extension YouTubePublicFeed {
    static func parse(_ data: Data, channel: String) throws -> Feed { try YouTubeAtomParser.parse(data, channel: channel) }
}
