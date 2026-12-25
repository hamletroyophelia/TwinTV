import Foundation
import Testing
@testable import TwinTV

@Suite("YouTube 与播放器去重优化")
struct YouTubeOptimizationTests {
    @Test("提取各类 YouTube 链接中的 11 位视频 ID")
    func extractVideoIDFromSupportedURLs() {
        let cases: [(String, String?)] = [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://m.youtube.com/watch?v=abcDEF_123-&t=42", "abcDEF_123-"),
            ("https://youtu.be/dQw4w9WgXcQ?si=xyz", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/9bZkp7q19f0", "9bZkp7q19f0"),
            ("https://www.youtube-nocookie.com/embed/9bZkp7q19f0", "9bZkp7q19f0"),
            ("https://www.youtube.com/live/jfKfPfyJRdk", "jfKfPfyJRdk"),
            ("https://www.youtube.com/watch?v=short", nil),
            ("https://www.youtube.com/@channel", nil),
            ("https://example.com/watch?v=dQw4w9WgXcQ", nil),
        ]
        for (raw, expected) in cases {
            let url = URL(string: raw)!
            #expect(YouTubeAPI.extractVideoID(from: url) == expected, "URL: \(raw)")
        }
    }

    @Test("parseWatchInfo 正确解析已点赞与已订阅状态")
    func parseWatchInfoParsesLikeAndSubscribeState() {
        let json: [String: Any] = [
            "contents": [
                "videoPrimaryInfoRenderer": [
                    "title": ["simpleText": "Test Video"]
                ],
                "videoSecondaryInfoRenderer": [
                    "owner": [
                        "videoOwnerRenderer": [
                            "title": ["simpleText": "Test Channel"],
                            "navigationEndpoint": ["browseEndpoint": ["browseId": "UC1234567890"]],
                        ]
                    ],
                    "subscribeButton": [
                        "subscribeButtonRenderer": [
                            "subscribed": true
                        ]
                    ],
                ],
                "likeButtonViewModel": [
                    "toggleButtonViewModel": [
                        "isToggled": true,
                        "defaultButtonViewModel": [
                            "buttonViewModel": ["title": "1.2万"]
                        ],
                    ]
                ],
            ]
        ]

        let info = YouTubeAPI.parseWatchInfo(json, videoID: "dQw4w9WgXcQ")
        #expect(info.title == "Test Video")
        #expect(info.channelID == "UC1234567890")
        #expect(info.likes == "1.2万")
        #expect(info.isLiked == true)
        #expect(info.isSubscribed == true)
    }

    @Test("parseWatchInfo 支持 likeStatusEntity 与 subscribeButtonViewModel")
    func parseWatchInfoParsesModernViewModels() {
        let json: [String: Any] = [
            "contents": [
                "videoSecondaryInfoRenderer": [
                    "subscribeButtonViewModel": ["isSubscribed": true]
                ],
                "likeStatusEntity": ["likeStatus": "LIKE"],
            ]
        ]
        let info = YouTubeAPI.parseWatchInfo(json, videoID: "dQw4w9WgXcQ")
        #expect(info.isLiked == true)
        #expect(info.isSubscribed == true)
    }

    @Test("YouTube 播放页与嵌入播放器不再调用 NSWorkspace.shared.open 跳转外部浏览器")
    func youtubePlayerDoesNotJumpToExternalBrowser() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/TwinTV/UI")
        for file in ["YouTubePlayerView.swift", "YouTubeEmbedPlayer.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(!source.contains("NSWorkspace.shared.open"), "\(file) 不应再调用 NSWorkspace.shared.open")
        }
    }

    @Test("PlayerSettingsPanel 包含弹幕、字幕与画面三栏")
    func playerSettingsPanelHasNoDuplicatePlaybackTab() {
        #expect(PlayerSettingsPanel.Tab.allCases == [.danmaku, .subtitle, .video])
    }

    @Test("双击视频画面默认绑定全屏放大与缩小还原")
    func doubleClickDefaultsToFullScreen() {
        #expect(PlayerPreferences.MouseTrigger.doubleClick.defaultAction == .fullScreen)
        #expect(PlayerPreferences.MouseTrigger.singleClick.defaultAction == .playPause)
        #expect(PlayerPreferences.MouseTrigger.scrollUp.defaultAction == .none)
        #expect(PlayerPreferences.MouseTrigger.scrollDown.defaultAction == .none)
        let key = PlayerPreferences.MouseTrigger.doubleClick.key
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(PlayerPreferences.action(for: .doubleClick) == .fullScreen)
    }

    @Test("extractJSONObject 正确从 watch HTML 中提取 ytInitialData（含嵌套花括号与转义引号）")
    func extractJSONObjectParsesWatchInitialData() throws {
        let html = """
            <html><script>var ytInitialData = {"contents":{"title":"hello {world} \\"ok\\""},"count":42};</script></html>
            """
        let obj = try #require(YouTubeAPI.extractJSONObject(from: html, after: "var ytInitialData ="))
        #expect((obj["count"] as? Int) == 42)
        let contents = try #require(obj["contents"] as? [String: Any])
        #expect((contents["title"] as? String) == "hello {world} \"ok\"")
    }

    @Test("parsePage 忽略 header chipBar 与频道简介弹窗里的 continuation，只取列表分页 token")
    func parsePageSkipsHeaderAndChipContinuations() {
        let json: [String: Any] = [
            "header": [
                "searchHeaderRenderer": [
                    "chipBar": [
                        "chipCloudRenderer": [
                            "chips": [[
                                "chipCloudChipRenderer": [
                                    "navigationEndpoint": [
                                        "continuationCommand": ["token": "WRONG_CHIP_TOKEN"]
                                    ]
                                ]
                            ]]
                        ]
                    ]
                ],
                "pageHeaderRenderer": [
                    "content": [
                        "showEngagementPanelEndpoint": [
                            "engagementPanel": [
                                "continuationItemRenderer": [
                                    "continuationEndpoint": [
                                        "continuationCommand": ["token": "WRONG_ABOUT_TOKEN"]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ],
            ],
            "contents": [
                "richGridRenderer": [
                    "header": [
                        "chipBarViewModel": [
                            "chips": [[
                                "continuationCommand": ["token": "WRONG_SORT_TOKEN"]
                            ]]
                        ]
                    ],
                    "contents": [
                        [
                            "continuationItemRenderer": [
                                "continuationEndpoint": [
                                    "continuationCommand": ["token": "REAL_PAGE_TOKEN"]
                                ]
                            ]
                        ]
                    ],
                ]
            ],
        ]
        let page = YouTubeAPI.parsePage(json)
        #expect(page.continuation == "REAL_PAGE_TOKEN")
    }

    @Test("parseLockup 正确区分频道页单行元数据、相关推荐双行元数据与直播徽标")
    func parseLockupHandlesChannelSingleRowAndLiveBadge() {
        let json: [String: Any] = [
            "contents": [
                [
                    "lockupViewModel": [
                        "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                        "contentId": "hUYP14z7zOQ",
                        "contentImage": [
                            "thumbnailViewModel": [
                                "image": ["sources": [["url": "//i.ytimg.com/vi/hUYP14z7zOQ/hq720.jpg"]]],
                                "overlays": [[
                                    "thumbnailBadgeViewModel": [
                                        "text": "23:06",
                                        "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT",
                                    ]
                                ]],
                            ]
                        ],
                        "metadata": [
                            "lockupMetadataViewModel": [
                                "title": ["content": "现实版电子游戏！"],
                                "metadata": [
                                    "contentMetadataViewModel": [
                                        "metadataRows": [[
                                            "metadataParts": [
                                                ["text": ["content": "7175万次观看"]],
                                                ["text": ["content": "8天前"]],
                                            ]
                                        ]]
                                    ]
                                ],
                            ]
                        ],
                    ]
                ],
                [
                    "lockupViewModel": [
                        "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                        "contentId": "live1234567",
                        "contentImage": [
                            "thumbnailViewModel": [
                                "image": ["sources": [["url": "https://i.ytimg.com/vi/live1234567/hq720.jpg"]]],
                                "overlays": [[
                                    "thumbnailBadgeViewModel": [
                                        "text": "直播",
                                        "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE",
                                    ]
                                ]],
                            ]
                        ],
                        "metadata": [
                            "lockupMetadataViewModel": [
                                "title": ["content": "24/7 Lofi Stream"],
                                "image": [
                                    "decoratedAvatarViewModel": [
                                        "browseEndpoint": ["browseId": "UCSJ4gkVC6NrvII8umztf0Ow"]
                                    ]
                                ],
                                "metadata": [
                                    "contentMetadataViewModel": [
                                        "metadataRows": [
                                            ["metadataParts": [["text": ["content": "Lofi Girl"]]]],
                                            ["metadataParts": [["text": ["content": "2.1万人正在观看"]]]],
                                        ]
                                    ]
                                ],
                            ]
                        ],
                    ]
                ],
            ]
        ]

        let page = YouTubeAPI.parsePage(json)
        #expect(page.videos.count == 2)

        let channelVideo = page.videos.first { $0.id == "hUYP14z7zOQ" }
        #expect(channelVideo?.channel == "")
        #expect(channelVideo?.views == "7175万次观看")
        #expect(channelVideo?.published == "8天前")
        #expect(channelVideo?.duration == "23:06")
        #expect(channelVideo?.thumbnail == "https://i.ytimg.com/vi/hUYP14z7zOQ/hq720.jpg")
        #expect(channelVideo?.isLive == false)

        let liveVideo = page.videos.first { $0.id == "live1234567" }
        #expect(liveVideo?.channel == "Lofi Girl")
        #expect(liveVideo?.channelID == "UCSJ4gkVC6NrvII8umztf0Ow")
        #expect(liveVideo?.views == "2.1万人正在观看")
        #expect(liveVideo?.isLive == true)
        #expect(liveVideo?.duration == "")
    }
}
