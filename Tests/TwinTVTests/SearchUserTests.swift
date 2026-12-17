import Foundation
import Testing
@testable import TwinTV

struct SearchUserTests {
    @Test func 解码UP主搜索结果并清理高亮标记() throws {
        let json = """
        {
          "page": 1,
          "numPages": 3,
          "result": [
            {
              "mid": 946974,
              "uname": "<em class=\\"keyword\\">影视飓风</em>",
              "usign": "无限进步！",
              "upic": "//i0.hdslb.com/bfs/face/abc.jpg",
              "fans": 12345678,
              "videos": 456,
              "level": 6,
              "is_live": 1,
              "room_id": 223344,
              "official_verify": { "type": 0, "desc": "bilibili 知名科技UP主" }
            }
          ]
        }
        """
        let page = try JSONDecoder().decode(SearchUserPage.self, from: Data(json.utf8))
        #expect(page.page == 1)
        #expect(page.numPages == 3)
        #expect(page.result.count == 1)
        let u = page.result[0]
        #expect(u.mid == 946974)
        #expect(u.plainName == "影视飓风")
        #expect(u.usign == "无限进步！")
        #expect(u.fans == 12345678)
        #expect(u.videos == 456)
        #expect(u.level == 6)
        #expect(u.isLive)
        #expect(u.roomID == 223344)
        #expect(u.verifyDesc == "bilibili 知名科技UP主")
        #expect(BiliImage.url(u.upic, BiliImage.faceExt)?.scheme == "https")
    }

    @Test func 搜索分栏包含UP主且排序参数正确() {
        #expect(SearchView.Kind.allCases.contains(.user))
        #expect(SearchView.Kind.user.rawValue == "bili_user")
        #expect(SearchView.Kind.user.title == "UP 主")
        #expect(BiliAPI.SearchUserOrder.allCases.map(\.rawValue) == ["", "fans", "level"])
    }
}
