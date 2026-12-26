import SwiftUI

/// 视频 / 直播简介的富文本，照 YouTube 网页版简介区的样式：
/// - 时间点（2:30、1:02:03）蓝色可点，点击跳到该时间；
/// - #话题 蓝色可点，点击搜索；
/// - 网址蓝色可点，用浏览器打开；指向 B 站视频 / YouTube 视频的链接与 BV 号在 App 内打开，并单独列成胶囊卡片；
/// - 长简介默认折叠，可展开。
/// 三个平台页面（B 站视频、YouTube、直播）共用，字体、行距、颜色统一。
struct RichDescription: View {
    let text: String
    var accent: Color = TwinTheme.bilibili
    var collapsedLines = 5
    /// 点击时间点；nil 时时间点只高亮不可点。
    var onSeek: ((Double) -> Void)?
    /// 点击 #话题。
    var onSearch: ((String) -> Void)?

    @State private var expanded = false
    @Environment(\.openCard) private var openCard

    static let linkColor = Color(red: 0.03, green: 0.4, blue: 0.85)

    var body: some View {
        let parsed = Self.parse(text)
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            Text(attributed(parsed.segments))
                .font(.system(size: TwinFont.Size.cardTitle))
                .lineSpacing(4)
                .foregroundStyle(TwinTheme.textStrong)
                .lineLimit(expanded ? nil : collapsedLines)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { handle($0) })
            if expanded, !parsed.videoLinks.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(parsed.videoLinks, id: \.self) { link in
                        Button { open(link) } label: { chip(link) }.buttonStyle(.twinPress)
                    }
                }
            }
            if isLong {
                Button(expanded ? "收起" : "展开全部") {
                    withAnimation(TwinMotion.quick) { expanded.toggle() }
                }
                .buttonStyle(.twinPress)
                .font(.system(size: TwinFont.Size.small, weight: .semibold))
                .foregroundStyle(TwinTheme.textSoft)
            }
        }
    }

    private var isLong: Bool { text.count > 140 || text.filter({ $0 == "\n" }).count >= collapsedLines }

    private func chip(_ link: VideoLink) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "play.rectangle.fill")
                .foregroundStyle(link.isYouTube ? TwinTheme.youtubeText : TwinTheme.bilibiliText)
            Text("·")
            Text(link.label).lineLimit(1)
        }
        .font(.system(size: TwinFont.Size.small, weight: .medium))
        .padding(.horizontal, TwinSpacing.sPlus)
        .frame(height: 26)
        .twinCapsule(.neutral)
        .contentShape(Capsule())
    }

    // MARK: 点击

    private func handle(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == "twintv" else {
            if let match = LinkRouter.parse(url) {
                openCard(match.cardItem)
                return .handled
            }
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = q.first?.value ?? ""
        switch url.host {
        case "seek": if let t = Double(value) { onSeek?(t) }
        case "search": onSearch?(value)
        case "bili": open(VideoLink(id: value, isYouTube: false, label: value))
        case "yt": open(VideoLink(id: value, isYouTube: true, label: value))
        default: break
        }
        return .handled
    }

    private func open(_ link: VideoLink) {
        openCard(VideoCardItem(
            id: link.id, cover: nil, title: link.label, author: "", viewCount: "", danmakuCount: "",
            rightBottomBadge: "", reason: "", promotionMark: nil,
            target: link.isYouTube ? .youtube(id: link.id) : .video(bvid: link.id)))
    }

    // MARK: 渲染

    private func attributed(_ segments: [Segment]) -> AttributedString {
        var out = AttributedString()
        for seg in segments {
            var piece = AttributedString(seg.text)
            switch seg.kind {
            case .plain: break
            case .time(let t):
                if onSeek != nil { piece.link = URL(string: "twintv://seek?t=\(t)") }
                piece.foregroundColor = Self.linkColor
            case .tag:
                if onSearch != nil {
                    piece.link = URL(string: "twintv://search?q=" + (seg.text.dropFirst().addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))
                }
                piece.foregroundColor = Self.linkColor
            case .url(let u):
                piece.link = u
                piece.foregroundColor = Self.linkColor
            case .video(let link):
                piece.link = URL(string: (link.isYouTube ? "twintv://yt?id=" : "twintv://bili?id=") + link.id)
                piece.foregroundColor = Self.linkColor
            }
            out += piece
        }
        return out
    }

    // MARK: 解析

    struct VideoLink: Hashable {
        var id: String
        var isYouTube: Bool
        var label: String
    }

    enum Kind { case plain, time(Double), tag, url(URL), video(VideoLink) }
    struct Segment { var text: String; var kind: Kind }

    private static let pattern = try! NSRegularExpression(pattern: [
        #"https?://[^\s<>"'，。、）)】]+"#,  // 网址
        #"\b[Bb][Vv]1[0-9A-Za-z]{9}\b"#,  // BV 号
        #"(?<![\d:])(?:\d{1,2}:)?\d{1,2}:\d{2}(?![\d:])"#,  // 时间点
        #"#[^\s#，。、!！?？:：]{1,40}"#,  // 话题
    ].joined(separator: "|"))

    static func parse(_ text: String) -> (segments: [Segment], videoLinks: [VideoLink]) {
        var segments: [Segment] = []
        var links: [VideoLink] = []
        let ns = text as NSString
        var cursor = 0
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                segments.append(Segment(text: ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), kind: .plain))
            }
            let token = ns.substring(with: m.range)
            let kind: Kind
            if token.hasPrefix("http") {
                if let link = videoLink(fromURL: token) {
                    kind = .video(link)
                    links.append(link)
                } else {
                    kind = URL(string: token).map { .url($0) } ?? .plain
                }
            } else if token.lowercased().hasPrefix("bv") {
                let link = VideoLink(id: "BV" + token.dropFirst(2), isYouTube: false, label: "BV" + token.dropFirst(2))
                kind = .video(link)
                links.append(link)
            } else if token.hasPrefix("#") {
                kind = .tag
            } else {
                let parts = token.split(separator: ":").compactMap { Double($0) }
                kind = .time(parts.reduce(0) { $0 * 60 + $1 })
            }
            segments.append(Segment(text: token, kind: kind))
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { segments.append(Segment(text: ns.substring(from: cursor), kind: .plain)) }
        var seen = Set<String>()
        return (segments, links.filter { seen.insert($0.id).inserted })
    }

    private static func videoLink(fromURL raw: String) -> VideoLink? {
        guard let url = URL(string: raw), let host = url.host?.lowercased() else { return nil }
        if host == "bilibili.com" || host.hasSuffix(".bilibili.com") {
            if let range = raw.range(of: #"BV1[0-9A-Za-z]{9}"#, options: .regularExpression) {
                let id = String(raw[range])
                return VideoLink(id: id, isYouTube: false, label: id)
            }
            return nil
        }
        if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" {
            let id: String?
            if host == "youtu.be" {
                id = url.pathComponents.dropFirst().first
            } else if url.path.hasPrefix("/shorts/") || url.path.hasPrefix("/live/") {
                id = url.pathComponents.dropFirst(2).first
            } else {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            }
            if let id, YouTubeEmbedView.isValid(id) { return VideoLink(id: id, isYouTube: true, label: "youtu.be/\(id)") }
        }
        return nil
    }
}
