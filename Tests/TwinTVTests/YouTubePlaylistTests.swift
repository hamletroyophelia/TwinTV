import Foundation
import Testing
@testable import TwinTV

@Suite("YouTube 频道播单解析与 UI 对齐")
struct YouTubePlaylistTests {
    @Test("parsePlaylistsPage 解析 2026 lockupViewModel 播单并跳过视频与 header continuation")
    func parseLockupPlaylistsAndSkipNonPlaylists() {
        let json: [String: Any] = [
            "header": [
                "pageHeaderRenderer": [
                    "chipBar": [
                        "continuationItemRenderer": [
                            "continuationEndpoint": [
                                "continuationCommand": ["token": "HEADER_WRONG_TOKEN"]
                            ]
                        ]
                    ]
                ]
            ],
            "contents": [
                "items": [
                    [
                        "lockupViewModel": [
                            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                            "contentId": "dQw4w9WgXcQ",
                            "metadata": [
                                "lockupMetadataViewModel": [
                                    "title": ["content": "Not a Playlist"]
                                ]
                            ],
                        ]
                    ],
                    [
                        "lockupViewModel": [
                            "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
                            "contentId": "PLBD2EF79FC075F5DA",
                            "contentImage": [
                                "collectionThumbnailViewModel": [
                                    "primaryThumbnail": [
                                        "thumbnailViewModel": [
                                            "image": [
                                                "sources": [
                                                    ["url": "//i.ytimg.com/vi/Mi22vI0lPhY/mqdefault.jpg", "width": 320],
                                                    ["url": "//i.ytimg.com/vi/Mi22vI0lPhY/hqdefault.jpg", "width": 480],
                                                ]
                                            ],
                                            "overlays": [[
                                                "thumbnailOverlayBadgeViewModel": [
                                                    "thumbnailBadges": [[
                                                        "thumbnailBadgeViewModel": [
                                                            "text": "12 个视频"
                                                        ]
                                                    ]]
                                                ]
                                            ]],
                                        ]
                                    ]
                                ]
                            ],
                            "metadata": [
                                "lockupMetadataViewModel": [
                                    "title": ["content": "Tech Channel of the Week"],
                                    "metadata": [
                                        "contentMetadataViewModel": [
                                            "metadataRows": [
                                                ["metadataParts": [["text": ["content": "播放列表"]]]],
                                                ["metadataParts": [["text": ["content": "更新于 2 天前"]]]],
                                                ["metadataParts": [["text": ["content": "查看完整播放列表"]]]],
                                            ]
                                        ]
                                    ],
                                ]
                            ],
                        ]
                    ],
                    [
                        "lockupViewModel": [
                            "contentType": "LOCKUP_CONTENT_TYPE_SHOW",
                            "contentId": "PLBsP89CPrMeNIuvr9j3_EQaMwaNJ6rhuQ",
                            "contentImage": [
                                "collectionThumbnailViewModel": [
                                    "primaryThumbnail": [
                                        "thumbnailViewModel": [
                                            "image": [
                                                "sources": [
                                                    ["url": "https://i.ytimg.com/vi/ifI_fwg55k8/hqdefault.jpg", "width": 480]
                                                ]
                                            ],
                                            "overlays": [[
                                                "thumbnailBadgeViewModel": ["text": "5 集"]
                                            ]],
                                        ]
                                    ]
                                ]
                            ],
                            "metadata": [
                                "lockupMetadataViewModel": [
                                    "title": ["content": "Retro Tech S2"],
                                    "metadata": [
                                        "contentMetadataViewModel": [
                                            "metadataRows": [
                                                ["metadataParts": [["text": ["content": "Retro Tech: Flying Cars"]]]],
                                                ["metadataParts": [["text": ["content": "查看完整播放列表"]]]],
                                            ]
                                        ]
                                    ],
                                ]
                            ],
                        ]
                    ],
                    [
                        "continuationItemRenderer": [
                            "continuationEndpoint": [
                                "continuationCommand": ["token": "REAL_PLAYLISTS_CONT"]
                            ]
                        ]
                    ],
                ]
            ],
        ]

        let page = YouTubeAPI.parsePlaylistsPage(json)
        #expect(page.items.count == 2)
        #expect(page.continuation == "REAL_PLAYLISTS_CONT")

        let first = page.items[0]
        #expect(first.id == "PLBD2EF79FC075F5DA")
        #expect(first.title == "Tech Channel of the Week")
        #expect(first.cover == "https://i.ytimg.com/vi/Mi22vI0lPhY/hqdefault.jpg")
        #expect(first.videoCountText == "12 个视频")
        #expect(first.updatedText == "更新于 2 天前")

        let second = page.items[1]
        #expect(second.id == "PLBsP89CPrMeNIuvr9j3_EQaMwaNJ6rhuQ")
        #expect(second.title == "Retro Tech S2")
        #expect(second.videoCountText == "5 集")
        #expect(second.channelName == "Retro Tech: Flying Cars")
    }

    @Test("parsePlaylistsPage 兼容旧版 gridPlaylistRenderer 与 playlistRenderer")
    func parseLegacyPlaylistRenderers() {
        let json: [String: Any] = [
            "contents": [
                [
                    "gridPlaylistRenderer": [
                        "playlistId": "PL_LEGACY_GRID_1",
                        "title": ["runs": [["text": "Smartphone Reviews"]]],
                        "thumbnail": [
                            "thumbnails": [
                                ["url": "//i.ytimg.com/vi/abc12345678/hqdefault.jpg"]
                            ]
                        ],
                        "videoCountShortText": ["simpleText": "48 个视频"],
                        "publishedTimeText": ["simpleText": "3周前更新"],
                        "shortBylineText": ["runs": [["text": "MKBHD"]]],
                    ]
                ],
                [
                    "playlistRenderer": [
                        "playlistId": "PL_LEGACY_LIST_2",
                        "title": ["simpleText": "Camera Comparisons"],
                        "thumbnails": [[
                            "thumbnails": [
                                ["url": "https://i.ytimg.com/vi/xyz98765432/hqdefault.jpg"]
                            ]
                        ]],
                        "videoCount": "19",
                        "longBylineText": ["simpleText": "Marques Brownlee"],
                    ]
                ],
            ]
        ]

        let page = YouTubeAPI.parsePlaylistsPage(json)
        #expect(page.items.count == 2)
        #expect(page.continuation == nil)

        #expect(page.items[0].id == "PL_LEGACY_GRID_1")
        #expect(page.items[0].title == "Smartphone Reviews")
        #expect(page.items[0].cover == "https://i.ytimg.com/vi/abc12345678/hqdefault.jpg")
        #expect(page.items[0].videoCountText == "48 个视频")
        #expect(page.items[0].updatedText == "3周前更新")
        #expect(page.items[0].channelName == "MKBHD")

        #expect(page.items[1].id == "PL_LEGACY_LIST_2")
        #expect(page.items[1].title == "Camera Comparisons")
        #expect(page.items[1].cover == "https://i.ytimg.com/vi/xyz98765432/hqdefault.jpg")
        #expect(page.items[1].videoCountText == "19 个视频")
        #expect(page.items[1].channelName == "Marques Brownlee")
    }

    @Test("parsePage 解析播单详情的 playlistVideoRenderer 与翻页 continuation")
    func parsePlaylistVideoRendererAndContinuation() {
        let json: [String: Any] = [
            "contents": [
                "playlistVideoListRenderer": [
                    "contents": [
                        [
                            "playlistVideoRenderer": [
                                "videoId": "0gfxIDmiud8",
                                "title": ["runs": [["text": "Tech Channel of the Week #1"]]],
                                "shortBylineText": [
                                    "runs": [[
                                        "text": "MKBHD",
                                        "navigationEndpoint": [
                                            "browseEndpoint": ["browseId": "UCBJycsmduvYEL83R_U4JriQ"]
                                        ],
                                    ]]
                                ],
                                "lengthText": ["simpleText": "1:37"],
                                "thumbnail": [
                                    "thumbnails": [
                                        ["url": "//i.ytimg.com/vi/0gfxIDmiud8/hqdefault.jpg"]
                                    ]
                                ],
                                "videoInfo": [
                                    "runs": [
                                        ["text": "42万次观看"],
                                        ["text": " • "],
                                        ["text": "10年前"],
                                    ]
                                ],
                            ]
                        ],
                        [
                            "continuationItemRenderer": [
                                "continuationEndpoint": [
                                    "continuationCommand": ["token": "PL_VIDEOS_NEXT_PAGE"]
                                ]
                            ]
                        ],
                    ]
                ]
            ]
        ]

        let page = YouTubeAPI.parsePage(json)
        #expect(page.videos.count == 1)
        #expect(page.continuation == "PL_VIDEOS_NEXT_PAGE")

        let video = page.videos[0]
        #expect(video.id == "0gfxIDmiud8")
        #expect(video.title == "Tech Channel of the Week #1")
        #expect(video.channel == "MKBHD")
        #expect(video.channelID == "UCBJycsmduvYEL83R_U4JriQ")
        #expect(video.duration == "1:37")
        #expect(video.views == "42万次观看")
        #expect(video.published == "10年前")
        #expect(video.thumbnail == "https://i.ytimg.com/vi/0gfxIDmiud8/hqdefault.jpg")
    }

    @Test("YouTubeChannelView 包含视频、播单、帖子三个标签")
    func youtubeChannelTabsIncludePlaylists() {
        #expect(YouTubeChannelView.Tab.allCases == [.videos, .playlists, .posts])
        #expect(YouTubeChannelView.Tab.playlists.title == "播单")
    }
}
