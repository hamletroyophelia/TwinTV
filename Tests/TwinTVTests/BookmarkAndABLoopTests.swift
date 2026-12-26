import Foundation
import Testing
@testable import TwinTV

@Suite("时间点书签与 A-B 片段循环")
struct BookmarkAndABLoopTests {
    @Test @MainActor func bookmarksKeepFirstPartCompatibilityAndSeparateOtherParts() throws {
        let name = "BV1234567890"
        var page = try JSONDecoder().decode(VideoPage.self, from: Data(#"{"cid":101,"page":1}"#.utf8))
        let first = BookmarkStore.videoKey(bvid: name, page: page)
        #expect(first == "bv:\(name)" && first == BookmarkStore.videoKey(bvid: name, page: nil))
        page.page = 2
        page.cid = 106
        let other = BookmarkStore.videoKey(bvid: name, page: page)
        #expect(other != first)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("records.json")
        let store = BookmarkStore(storageURL: file)
        _ = store.mark(key: other, title: "Part 2", time: 43.5)
        _ = store.mark(key: first, title: "Part 1", time: .nan)
        store.flush()
        let reopen = BookmarkStore(storageURL: file)
        #expect(reopen.bookmarks(for: other).first?.timeSeconds == 43.5)
        #expect(reopen.bookmarks(for: first).isEmpty)
    }

    @Test("BookmarkStore 支持添加、按时间排序、修改备注、删除与磁盘持久化")
    @MainActor
    func bookmarkStoreCRUDAndPersistence() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-bm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("bookmarks.json")

        let store = BookmarkStore(storageURL: fileURL)
        let b2 = store.add(videoKey: "bv:BV1xx411c7mD", title: "Demo", timeSeconds: 120, note: "后半段")
        let b1 = store.add(videoKey: "bv:BV1xx411c7mD", title: "Demo", timeSeconds: 30, note: "  开场要点  ")
        _ = store.add(videoKey: "yt:dQw4w9WgXcQ", title: "YT", timeSeconds: 45, note: "副歌")

        let list = store.bookmarks(for: "bv:BV1xx411c7mD")
        #expect(list.map(\.id) == [b1.id, b2.id])
        #expect(list.first?.note == "开场要点")

        store.updateNote(id: b2.id, note: "更新后的备注")
        #expect(store.bookmarks(for: "bv:BV1xx411c7mD").last?.note == "更新后的备注")

        // 轮询等待后台异步落盘完成后再验证持久化（避免并行测试下固定 sleep 抖动）。
        var reloaded = BookmarkStore(storageURL: fileURL)
        for _ in 0..<50 {
            if reloaded.bookmarks(for: "bv:BV1xx411c7mD").count == 2,
               reloaded.bookmarks(for: "yt:dQw4w9WgXcQ").count == 1
            {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
            reloaded = BookmarkStore(storageURL: fileURL)
        }
        #expect(reloaded.bookmarks(for: "bv:BV1xx411c7mD").count == 2)
        #expect(reloaded.bookmarks(for: "yt:dQw4w9WgXcQ").count == 1)

        reloaded.remove(id: b1.id)
        #expect(reloaded.bookmarks(for: "bv:BV1xx411c7mD").count == 1)
    }

    @Test("ABLoopState 三段式标记、自动纠偏 A<B、过短保护与回跳判定")
    func abLoopStateMachine() {
        var loop = ABLoopState()
        #expect(!loop.hasMark)
        #expect(!loop.isLooping)
        #expect(loop.loopTarget(for: 10) == nil)

        // 1. 设 A 点
        let m1 = loop.mark(at: 40)
        #expect(m1.contains("A 点"))
        #expect(loop.start == 40)
        #expect(loop.end == nil)
        #expect(loop.loopTarget(for: 50) == nil)

        // 2. 设 B 点在 A 点之前：自动交换保证 start < end
        let m2 = loop.mark(at: 15)
        #expect(m2.contains("A-B 循环"))
        #expect(loop.start == 15)
        #expect(loop.end == 40)
        #expect(loop.isLooping)
        #expect(loop.loopTarget(for: 39.9) == nil)
        #expect(loop.loopTarget(for: 40.0) == 15)
        #expect(loop.loopTarget(for: 45.0) == 15)

        // 3. 再按一次清除
        let m3 = loop.mark(at: 20)
        #expect(m3.contains("关闭"))
        #expect(!loop.hasMark)
        #expect(loop.loopTarget(for: 45.0) == nil)

        // 4. 间隔小于 0.5 秒自动取消
        _ = loop.mark(at: 10)
        let m4 = loop.mark(at: 10.2)
        #expect(m4.contains("过短"))
        #expect(!loop.hasMark)
    }
}
