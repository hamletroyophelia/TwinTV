import Foundation
import Testing
@testable import TwinTV

@Suite("创作者主页横幅、简介与 UP 主播单解码")
struct SpaceProfileAndPlaylistTests {
    @Test("SpaceProfile 正确解码横幅头图（含协议归一化）与签名简介")
    func decodeSpaceProfileBannerAndBio() throws {
        let json = """
        {
          "card": {
            "mid": "946974",
            "name": "影视飓风",
            "face": "https://i0.hdslb.com/bfs/face/ysjf.jpg",
            "sign": "无限进步！｜商务合作请联系邮箱",
            "fans": 12000000,
            "attention": 128,
            "level_info": { "current_level": 6 },
            "Official": { "title": "bilibili 知名科技UP主" },
            "vip": { "vipStatus": 1 }
          },
          "space": {
            "s_img": "http://i0.hdslb.com/bfs/space/small.png",
            "l_img": "http://i2.hdslb.com/bfs/space/large.png"
          },
          "following": true,
          "archive_count": 680,
          "follower": 12345678,
          "like_num": 98765432
        }
        """
        let profile = try JSONDecoder().decode(SpaceProfile.self, from: Data(json.utf8))
        #expect(profile.mid == 946974)
        #expect(profile.name == "影视飓风")
        #expect(profile.sign == "无限进步！｜商务合作请联系邮箱")
        #expect(profile.banner == "https://i2.hdslb.com/bfs/space/large.png")
        #expect(profile.official == "bilibili 知名科技UP主")
        #expect(profile.isVip == true)
        #expect(profile.following == true)
        #expect(profile.fans == 12345678)
        #expect(profile.archiveCount == 680)
    }

    @Test("SpacePlaylistPage 同时解码合集（seasons_list）与视频列表（series_list）")
    func decodeSpacePlaylists() throws {
        let json = """
        {
          "items_lists": {
            "page": { "page_num": 1, "page_size": 20, "total": 32 },
            "seasons_list": [
              {
                "meta": {
                  "season_id": 2046621,
                  "mid": 946974,
                  "name": "合集·样片日记",
                  "title": "样片日记",
                  "cover": "https://archive.biliimg.com/bfs/archive/season.jpg",
                  "description": "拍样片的日常记录",
                  "total": 26,
                  "ptime": 1704877200
                }
              }
            ],
            "series_list": [
              {
                "meta": {
                  "series_id": 889900,
                  "mid": 946974,
                  "name": "器材评测",
                  "description": "相机与镜头评测合辑",
                  "total": 14,
                  "mtime": 1704900000
                },
                "archives": [
                  { "pic": "http://i0.hdslb.com/bfs/archive/series_fallback.jpg" }
                ]
              }
            ]
          }
        }
        """
        let page = try JSONDecoder().decode(SpacePlaylistPage.self, from: Data(json.utf8))
        #expect(page.total == 32)
        #expect(page.hasNext == true)
        #expect(page.items.count == 2)

        let season = page.items[0]
        #expect(season.kind == .season)
        #expect(season.playlistID == 2046621)
        #expect(season.title == "样片日记")
        #expect(season.cover == "https://archive.biliimg.com/bfs/archive/season.jpg")
        #expect(season.total == 26)

        let series = page.items[1]
        #expect(series.kind == .series)
        #expect(series.playlistID == 889900)
        #expect(series.title == "器材评测")
        #expect(series.cover == "http://i0.hdslb.com/bfs/archive/series_fallback.jpg")
        #expect(series.total == 14)
    }

    @Test("SpacePlaylistArchivePage 兼容合集（page_num/page_size）与视频列表（num/size）分页结构")
    func decodeSpacePlaylistArchives() throws {
        let seasonJSON = """
        {
          "archives": [
            {
              "aid": 238588630,
              "bvid": "BV1be41127ft",
              "title": "零下26度的新疆，跟着影视飓风去拍样片！",
              "pic": "http://i2.hdslb.com/bfs/archive/sample.jpg",
              "duration": 974,
              "pubdate": 1704877200,
              "stat": { "view": 3335805, "danmaku": 15368 }
            }
          ],
          "page": { "page_num": 1, "page_size": 30, "total": 45 }
        }
        """
        let seasonPage = try JSONDecoder().decode(SpacePlaylistArchivePage.self, from: Data(seasonJSON.utf8))
        #expect(seasonPage.items.count == 1)
        #expect(seasonPage.items[0].bvid == "BV1be41127ft")
        #expect(seasonPage.items[0].view == 3335805)
        #expect(seasonPage.items[0].danmaku == 15368)
        #expect(seasonPage.hasNext == true)

        let seriesJSON = """
        {
          "archives": [
            {
              "aid": 100200,
              "bvid": "BV1xx411c7mD",
              "title": "镜头对比",
              "pic": "https://i0.hdslb.com/bfs/archive/lens.jpg",
              "duration": 612,
              "ctime": 1704900000,
              "stat": { "view": 120000, "danmaku": 450 }
            }
          ],
          "page": { "num": 1, "size": 30, "total": 14 }
        }
        """
        let seriesPage = try JSONDecoder().decode(SpacePlaylistArchivePage.self, from: Data(seriesJSON.utf8))
        #expect(seriesPage.items.count == 1)
        #expect(seriesPage.items[0].bvid == "BV1xx411c7mD")
        #expect(seriesPage.hasNext == false)
    }

    @Test("YouTubeAPI.parseChannelInfo 优先提取最高清横幅图与 channelMetadataRenderer 完整简介")
    func parseYouTubeChannelBannerAndFullBio() {
        let json: [String: Any] = [
            "header": [
                "pageHeaderViewModel": [
                    "title": ["dynamicTextViewModel": ["text": ["content": "Marques Brownlee"]]],
                    "banner": [
                        "imageBannerViewModel": [
                            "image": [
                                "sources": [
                                    ["url": "https://yt3.googleusercontent.com/banner=w1060", "width": 1060, "height": 175],
                                    ["url": "https://yt3.googleusercontent.com/banner=w2560", "width": 2560, "height": 424],
                                    ["url": "https://yt3.googleusercontent.com/banner=w1707", "width": 1707, "height": 283],
                                ]
                            ]
                        ]
                    ],
                    "image": [
                        "decoratedAvatarViewModel": [
                            "avatar": [
                                "avatarViewModel": [
                                    "image": [
                                        "sources": [
                                            ["url": "https://yt3.ggpht.com/avatar=s88", "width": 88, "height": 88],
                                            ["url": "https://yt3.ggpht.com/avatar=s176", "width": 176, "height": 176],
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ],
                    "description": [
                        "descriptionPreviewViewModel": [
                            "description": ["content": "MKBHD: Quality Tech Videos..."]
                        ]
                    ],
                    "metadata": [
                        "contentMetadataViewModel": [
                            "metadataRows": [
                                ["metadataParts": [["text": ["content": "@mkbhd"]]]],
                                [
                                    "metadataParts": [
                                        ["text": ["content": "2000万位订阅者"]],
                                        ["text": ["content": "1700 个视频"]],
                                    ]
                                ],
                            ]
                        ]
                    ],
                ]
            ],
            "metadata": [
                "channelMetadataRenderer": [
                    "title": "Marques Brownlee",
                    "description": "MKBHD: Quality Tech Videos | YouTuber | Geek\n\nbusiness@MKBHD.com\n\nNYC",
                ]
            ],
            "subscribeButtonViewModel": ["isSubscribed": false],
        ]
        let info = YouTubeAPI.parseChannelInfo(json, channelID: "UCBJycsmduvYEL83R_U4JriQ")
        #expect(info.name == "Marques Brownlee")
        #expect(info.banner == "https://yt3.googleusercontent.com/banner=w2560")
        #expect(info.avatar == "https://yt3.ggpht.com/avatar=s176")
        #expect(info.handle == "@mkbhd")
        #expect(info.subscribers == "2000万位订阅者")
        #expect(info.videoCount == "1700 个视频")
        #expect(info.description == "MKBHD: Quality Tech Videos | YouTuber | Geek\n\nbusiness@MKBHD.com\n\nNYC")
    }
}
