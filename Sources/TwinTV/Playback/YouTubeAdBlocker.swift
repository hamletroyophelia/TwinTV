import Foundation
import WebKit

/// YouTube 嵌入式播放器多层广告屏蔽：
/// 1. WebKit 内容拦截规则（`WKContentRuleList`）在网络层直接阻断广告与埋点域名；
/// 2. 导航策略拦截广告跳转域名；
/// 3. 页内 CSS 隐藏浮层 / 横幅广告，配合桥接脚本的既有 250ms 心跳自动静音快进并点击“跳过广告”。
enum YouTubeAdBlocker {
    static let contentRuleListIdentifier = "com.wiliwili.mac.youtube.adblock.v1"

    /// 已知 YouTube / Google 广告与追踪域名（用于导航拦截）。
    static let blockedAdHosts = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "pagead2.googlesyndication.com",
    ]

    static func isAdHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return blockedAdHosts.contains { lower == $0 || lower.hasSuffix(".\($0)") }
    }

    /// WebKit 内容拦截规则 JSON：屏蔽广告请求与统计上报，保留正常视频流与嵌入播放器资源。
    static let contentRuleListJSON = #"""
        [
          {
            "trigger": { "url-filter": ".*doubleclick\\.net/.*" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": ".*googlesyndication\\.com/.*" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": ".*googleadservices\\.com/.*" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": ".*adservice\\.google\\.com/.*" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*youtube(-nocookie)?\\.com/(api/stats/ads|pagead/|ptracking|get_midroll_info).*" },
            "action": { "type": "block" }
          }
        ]
        """#

    /// 页内隐藏广告浮层、横幅与问卷的 CSS（仅在开启广告屏蔽时生效）。
    static let cosmeticCSS = [
        ".ytp-ad-overlay-container,.ytp-ad-text-overlay,.ytp-ad-image-overlay,.ytp-ad-module,",
        ".ytp-ad-player-overlay,.ytp-ad-player-overlay-layout,.ytp-ad-action-interstitial,",
        ".ytp-ad-message-container,.ytp-ad-survey-player-overlay,.ytp-featured-product,",
        ".ytp-suggested-action-badge{display:none!important}",
    ].joined()

    /// 将内容拦截规则安装或移除出指定 `WKUserContentController`。
    @MainActor
    static func applyContentRules(to controller: WKUserContentController, enabled: Bool) {
        controller.removeAllContentRuleLists()
        guard enabled else { return }
        WKContentRuleListStore.default()?.compileContentRuleList(
            forIdentifier: contentRuleListIdentifier,
            encodedContentRuleList: contentRuleListJSON
        ) { [weak controller] ruleList, _ in
            guard let ruleList, let controller else { return }
            controller.add(ruleList)
        }
    }
}
