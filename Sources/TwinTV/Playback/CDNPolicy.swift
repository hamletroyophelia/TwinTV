import Foundation

/// 播放线路策略：只走 B 站官方 CDN，不让 PCDN（用户家中设备组成的 P2P 节点）和非媒体域名影响播放。
///
/// - 点播：只用官方地址（upos 镜像优先）；全是 PCDN 时才把文件路径改写到官方镜像作为最后尝试。
/// - 直播：PCDN 主机直接丢弃。
/// - 转发服务器只代理白名单域名（`isAllowedMediaHost`），广告、统计等域名一律拒绝。
///
/// PCDN 的识别特征（社区客户端的通行做法）：`*.mcdn.bilivideo.cn`、`*.szbdyd.com`、`*.mountaintoys.cn`、
/// 主机是 IP 地址、或使用 443 以外的端口（PCDN 常见 4480/4483/8082 等）。
enum CDNPolicy {
    /// 设置键：替换 PCDN 时使用的官方镜像。
    static let mirrorKey = "cdn.mirror"
    static let defaultMirror = "upos-sz-mirrorcos.bilivideo.com"
    /// 参考 Biliverse/Universe Redirect 优选官方高速 UpOS 镜像（国内腾讯/阿里/华为云 + 海外 Akamai）。
    static let mirrors = [
        "upos-sz-mirrorcos.bilivideo.com",
        "upos-sz-mirrorali.bilivideo.com",
        "upos-sz-mirrorhw.bilivideo.com",
        "upos-sz-estgcos.bilivideo.com",
        "upos-sz-estghw.bilivideo.com",
        "upos-sz-mirror08c.bilivideo.com",
        "upos-hz-mirrorakam.akamaized.net",
    ]

    private static let pcdnMarkers = ["mcdn.bilivideo", "szbdyd.com", "mountaintoys", ".p2p.", "pcdn", ".bcache.", "mcdn."]
    private static let mediaSuffixes = ["bilivideo.com", "bilivideo.cn", "acgvideo.com", "hdslb.com", "bilibili.com", "akamaized.net"]

    static func isPCDN(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        if let port = url.port, port != 443 { return true }
        if host.split(separator: ".").allSatisfy({ Int($0) != nil }) || host.contains(":") { return true }
        return pcdnMarkers.contains { host.contains($0) }
    }

    /// 转发服务器可以访问的主机：B 站媒体域名，且不是 PCDN。
    static func isAllowedMediaHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.scheme == "https" || url.scheme == "http" else { return false }
        return !isPCDN(url) && mediaSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// 点播地址列表：只用官方地址，upos 排前、去重。PCDN 地址不用；只有在一个官方地址都没有时，
    /// 才把 PCDN 地址里的原始文件路径（/upgcxcode/…）换到官方镜像作为最后的尝试。
    static func vodURLs(_ raw: [String]) -> [URL] {
        let urls = raw.compactMap(URL.init(string:))
        var official: [URL] = []
        for url in urls where isAllowedMediaHost(url) && !official.contains(url) { official.append(url) }
        if !official.isEmpty { return official.sorted { rank($0) < rank($1) } }

        let mirror = UserDefaults.standard.string(forKey: mirrorKey) ?? defaultMirror
        return urls.compactMap { url -> URL? in
            guard isPCDN(url), var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                c.path.contains("/upgcxcode/")
            else { return nil }
            c.host = mirror
            c.port = nil
            c.scheme = "https"
            return c.url
        }
    }

    /// 直播地址：只保留官方节点。
    static func liveURLs(_ urls: [URL]) -> [URL] {
        urls.filter(isAllowedMediaHost)
    }

    /// upos 镜像最优先，其次 cn-*.bilivideo.com 边缘节点。
    private static func rank(_ url: URL) -> Int {
        let host = url.host ?? ""
        if host.hasPrefix("upos-") { return 0 }
        if host.hasSuffix(".bilivideo.com") { return 1 }
        return 2
    }
}
