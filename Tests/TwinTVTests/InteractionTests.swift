import Foundation
import Testing
@testable import TwinTV

@Suite struct InteractionTests {
    static func comment(like: Int, action: Int) throws -> TwinTV.Comment {
        let json = """
        {"rpid": 7, "ctime": 1, "like": \(like), "action": \(action), "rcount": 0,
         "member": {"mid": "1", "uname": "某人", "avatar": ""},
         "content": {"message": "好", "pictures": [{"img_src": "//i0.hdslb.com/a.jpg"}, {"img_src": "//i0.hdslb.com/b.jpg"}]}}
        """
        return try JSONDecoder().decode(TwinTV.Comment.self, from: Data(json.utf8))
    }

    // MARK: 评论点赞

    @Test func 点赞后计数加一并标记为已赞() throws {
        let liked = try Self.comment(like: 10, action: 0).togglingLike()
        #expect(liked.action == 1)
        #expect(liked.like == 11)
    }

    @Test func 取消点赞后计数减一() throws {
        let unliked = try Self.comment(like: 10, action: 1).togglingLike()
        #expect(unliked.action == 0)
        #expect(unliked.like == 9)
    }

    @Test func 点赞数不会减成负数() throws {
        // 服务端计数有延迟：本地显示 0 赞但自己已赞时取消，不该出现 -1。
        #expect(try Self.comment(like: 0, action: 1).togglingLike().like == 0)
    }

    @Test func 踩过的评论点赞后变成已赞() throws {
        // action == 2 是“踩”：点赞覆盖它。
        let liked = try Self.comment(like: 3, action: 2).togglingLike()
        #expect(liked.action == 1)
        #expect(liked.like == 4)
    }

    // MARK: 图片查看

    @Test func 评论图片给出原图地址() throws {
        let urls = try Self.comment(like: 0, action: 0).pictureURLs
        #expect(urls.map(\.absoluteString) == ["https://i0.hdslb.com/a.jpg", "https://i0.hdslb.com/b.jpg"])
    }

    @Test func 图片查看器翻页在首尾停住() {
        var viewer = ImageViewerState(urls: [URL(string: "https://a/1")!, URL(string: "https://a/2")!, URL(string: "https://a/3")!], index: 1)
        viewer.step(1)
        #expect(viewer.index == 2)
        viewer.step(1)
        #expect(viewer.index == 2)
        viewer.step(-5)
        #expect(viewer.index == 0)
        #expect(viewer.canGoBack == false)
        #expect(viewer.canGoForward == true)
    }

    @Test func 起始下标越界时取最近的一张() {
        #expect(ImageViewerState(urls: [URL(string: "https://a/1")!], index: 9).index == 0)
    }

    // MARK: 弹幕

    @Test func 弹幕带上自己的编号() throws {
        // p = 时间,类型,字号,颜色,发送时间,弹幕池,用户hash,dmid,等级
        let item = try #require(DanmakuItem(text: "前方高能", attributes: "12.5,1,25,16777215,1700000000,0,abcd,1234567890123,5"))
        #expect(item.dmid == "1234567890123")
        #expect(item.with(text: "前方高能 ×3").dmid == "1234567890123")
    }

    @Test func 直播弹幕没有编号() {
        #expect(DanmakuItem(live: "来了", time: 0, color: 0xFFFFFF).dmid.isEmpty)
    }

    @Test func 屏蔽一条弹幕把它的内容加进屏蔽词且不重复() {
        let once = DanmakuFilter.appending(blockWord: "哈哈哈", to: "已有的词")
        #expect(once == "已有的词\n哈哈哈")
        #expect(DanmakuFilter.appending(blockWord: "哈哈哈", to: once) == once)
        #expect(DanmakuFilter.appending(blockWord: "  ", to: once) == once)
        #expect(DanmakuFilter.appending(blockWord: "第一个", to: "") == "第一个")
    }

    @Test func 合并弹幕的计数后缀不进屏蔽词() {
        // 合并重复后显示成“哈哈哈 ×12”，屏蔽的应是原文。
        #expect(DanmakuFilter.originalText("哈哈哈 ×12") == "哈哈哈")
        #expect(DanmakuFilter.originalText("普通弹幕") == "普通弹幕")
    }
}
