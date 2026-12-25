import Foundation
import Testing
@testable import TwinTV

@Suite struct FollowedLiveTests {
    @Test func 推荐卡片没有开播状态时仍算正在直播() throws {
        let room = try Self.room(#"""
        {"roomid": 5, "uid": 9, "title": "在播", "uname": "主播", "online": 3,
         "cover": "https://example.com/a.jpg", "area_name": "虚拟主播"}
        """#)
        #expect(room.roomID == 5)
        #expect(room.uid == 9)
        #expect(room.liveStatus == 1)
        #expect(room.cover == "https://example.com/a.jpg")
        #expect(room.areaName == "虚拟主播")
        #expect(!room.following)
        var followed = room
        followed.following = true
        let card = VideoCardItem(live: followed, index: 0)
        #expect(card.id == "live-0-5")
        #expect(card.reason == "已关注")
        #expect(card.target == .live(roomID: 5))
    }

    @Test func 关注房间认room_id封面回退和开播状态() throws {
        let offline = try Self.room(#"""
        {"room_id": "42", "uid": "99", "title": "", "uname": "阿B", "online": 0, "live_status": 0,
         "cover_from_user": "", "keyframe": "https://example.com/k.jpg", "face": "https://example.com/f.jpg",
         "area_name": "网游", "area_v2_name": "英雄联盟", "area_v2_parent_name": "网游",
         "watched_show": {"text_large": "1.2万人看过"}}
        """#)
        #expect(offline.roomID == 42)
        #expect(offline.uid == 99)
        #expect(offline.liveStatus == 0)
        #expect(offline.cover == "https://example.com/k.jpg")
        #expect(offline.areaName == "英雄联盟")
        #expect(offline.watchedText == "1.2万人看过")
        let card = VideoCardItem(followed: offline)
        #expect(card.id == "follow-42")
        #expect(card.title == "阿B")
        #expect(card.authorName == "阿B")
        #expect(card.reason == "未开播")
        #expect(card.viewCount == "1.2万人看过")
        #expect(card.rightBottomBadge == "英雄联盟")
        #expect(card.target == .live(roomID: 42))

        let carousel = try Self.room(#"""
        {"room_id": 7, "live_status": "2", "title": "回放", "uname": "轮", "face": "https://example.com/f.jpg"}
        """#)
        #expect(carousel.liveStatus == 2)
        #expect(carousel.cover == "https://example.com/f.jpg")
        #expect(VideoCardItem(followed: carousel).reason == "轮播")

        let living = try Self.room(#"""
        {"room_id": 8, "live_status": 1, "title": "今晚", "uname": "播", "online": 12}
        """#)
        let livingCard = VideoCardItem(followed: living)
        #expect(livingCard.reason == "直播中")
        #expect(!livingCard.viewCount.isEmpty)

        let explicitNull = try Self.room(#"{"roomid": 1, "live_status": null, "title": "空"}"#)
        #expect(explicitNull.liveStatus == 0)
    }

    @Test func 关注页同时接受rooms和list() throws {
        let fromRooms = try JSONDecoder().decode(LiveFollowPage.self, from: Data(#"""
        {"rooms": [{"room_id": 3, "uname": "a", "live_status": 1}], "count": "8", "live_count": 3}
        """#.utf8))
        #expect(fromRooms.rooms.map(\.roomID) == [3])
        #expect(fromRooms.rooms[0].following)
        #expect(fromRooms.count == 8)
        #expect(fromRooms.liveCount == 3)

        let fromList = try JSONDecoder().decode(LiveFollowPage.self, from: Data(#"""
        {"rooms": [], "list": [{"room_id": 8, "title": "没开播", "live_status": 0}], "count": 1}
        """#.utf8))
        #expect(fromList.rooms.map(\.roomID) == [8])
        #expect(fromList.rooms[0].following)
        #expect(fromList.rooms[0].liveStatus == 0)
        #expect(fromList.liveCount == 0)
    }

    @Test func 先翻完正在直播再接未开播并在刷新时换掉旧列表() throws {
        var lists = FollowedLiveLists()
        lists.take(LiveFollowPage(rooms: try Self.rooms(1...20), count: 40, liveCount: 25))
        #expect(lists.live.map(\.roomID) == Array(1...20))
        #expect(lists.liveTotal == 25)
        #expect(lists.phase == .live(page: 2))

        lists.take(LiveFollowPage(rooms: try Self.rooms(21...21)))
        #expect(lists.live.map(\.roomID) == Array(1...21))
        #expect(lists.phase == .offline(page: 1))

        lists.take(LiveFollowPage(rooms: try Self.rooms([21, 21, 30, 0]), count: 2))
        #expect(lists.offline.map(\.roomID) == [21, 30])
        #expect(lists.offlineTotal == 2)
        #expect(lists.phase == .done)
        #expect(lists.liveTotal == 25)

        let frozen = lists.live.count
        lists.take(LiveFollowPage(rooms: try Self.rooms(1...1)))
        #expect(lists.live.count == frozen)

        lists.phase = .live(page: 1)
        lists.take(LiveFollowPage(rooms: try Self.rooms(9...9), count: 0, liveCount: 1))
        #expect(lists.live.map(\.roomID) == [9])
        #expect(lists.offline.isEmpty)
        #expect(lists.offlineTotal == 0)
        #expect(lists.phase == .offline(page: 1))
    }

    @Test func 未开播关注接口走userFollowing并识别room_cover与totalPage翻页() throws {
        #expect(BiliAPI.followedOfflineList.hasSuffix("/xlive/web-ucenter/user/following"))
        let page = try JSONDecoder().decode(LiveFollowPage.self, from: Data(#"""
        {
          "list": [
            {"roomid": 101, "uid": 1, "uname": "离线主播", "title": "休息中", "live_status": 0,
             "room_cover": "https://example.com/rc.jpg", "area_name_v2": "单机游戏"}
          ],
          "count": 25,
          "live_count": 5,
          "totalPage": 2
        }
        """#.utf8))
        #expect(page.rooms.count == 1)
        #expect(page.rooms[0].cover == "https://example.com/rc.jpg")
        #expect(page.rooms[0].areaName == "单机游戏")
        #expect(page.totalPage == 2)

        var lists = FollowedLiveLists()
        lists.phase = .offline(page: 1)
        lists.take(page)
        #expect(lists.phase == .offline(page: 2))
    }

    private static func room(_ json: String) throws -> LiveRoom {
        try JSONDecoder().decode(LiveRoom.self, from: Data(json.utf8))
    }

    private static func rooms(_ ids: some Sequence<Int>) throws -> [LiveRoom] {
        try ids.map { id in
            try room(id == 0 ? #"{"title":"缺房间号"}"# : #"{"room_id":\#(id),"uname":"u\#(id)"}"#)
        }
    }
}
