import Foundation
import Testing
@testable import TwinTV

@Suite("P3：下载状态机与 API 宽容解码测试")
struct DownloadAndAPIDecodingTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-dl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func waitUntil(timeoutMs: Int = 1000, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("DownloadManager 启动恢复：未完成任务置为暂停、缺失文件标为失败、清理孤儿分片")
    @MainActor
    func downloadManagerRecoveryAndOrphanCleanup() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("downloads.json")
        let partialDir = dir.appendingPathComponent("partial", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)

        let existingFile = dir.appendingPathComponent("ok.mp4")
        try Data("ok".utf8).write(to: existingFile)

        let seed: [DownloadItem] = [
            DownloadItem(id: "BV1-101", bvid: "BV1", cid: 101, title: "进行中", state: .downloading),
            DownloadItem(id: "BV2-102", bvid: "BV2", cid: 102, title: "缺失文件", state: .done, filePath: dir.appendingPathComponent("missing.mp4").path),
            DownloadItem(id: "BV3-103", bvid: "BV3", cid: 103, title: "完整文件", state: .done, total: 2048, filePath: existingFile.path),
        ]
        try JSONEncoder().encode(seed).write(to: storeURL)

        let keptPart = partialDir.appendingPathComponent("BV1-101-80-v.part")
        let orphanPart = partialDir.appendingPathComponent("BV999-999-80-v.part")
        try Data("keep".utf8).write(to: keptPart)
        try Data("drop".utf8).write(to: orphanPart)

        let manager = DownloadManager(storeURL: storeURL, partialDirectory: partialDir) { _, _, _ in
            throw CancellationError()
        }

        #expect(manager.item(bvid: "BV1", cid: 101)?.state == .paused)
        #expect(manager.item(bvid: "BV2", cid: 102)?.state == .failed)
        #expect(manager.item(bvid: "BV2", cid: 102)?.error == "文件已不在原位置")
        #expect(manager.localFile(cid: 103)?.url == existingFile)
        #expect(manager.localFile(cid: 102) == nil)
        #expect(manager.completedBytes == 2048)
        #expect(FileManager.default.fileExists(atPath: keptPart.path))
        #expect(!FileManager.default.fileExists(atPath: orphanPart.path))
    }

    @Test("DownloadManager 入队完成、失败重试、暂停不报错与移除清理分片")
    @MainActor
    func downloadManagerLifecycleTransitions() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("downloads.json")
        let partialDir = dir.appendingPathComponent("partial", isDirectory: true)
        let outFile = dir.appendingPathComponent("video.mp4")
        try Data("mp4data".utf8).write(to: outFile)

        final class AttemptCounter: @unchecked Sendable {
            var count = 0
        }
        let counter = AttemptCounter()

        let manager = DownloadManager(storeURL: storeURL, partialDirectory: partialDir) { _, onProgress, onStage in
            counter.count += 1
            if counter.count == 1 {
                throw URLError(.timedOut)
            }
            onProgress(500, 1000)
            onStage("合并中")
            return DownloadManager.Result(file: outFile, quality: "1080P", bytes: 1000)
        }

        // 首次失败：暴露友好中文错误信息。
        manager.enqueue(bvid: "BV1xx411c7mD", cid: 1001, title: "测试视频")
        await waitUntil { manager.item(cid: 1001)?.state == .failed }
        #expect(manager.item(cid: 1001)?.error.contains("超时") == true)

        // 重试成功：进入 done 并可被 localFile(cid:) 检索。
        manager.resume("BV1xx411c7mD-1001")
        await waitUntil { manager.item(cid: 1001)?.state == .done }
        #expect(manager.item(cid: 1001)?.qualityName == "1080P")
        #expect(manager.localFile(cid: 1001)?.url == outFile)

        // 写入一个模拟分片并移除任务：分片被清理且列表移除。
        let partFile = partialDir.appendingPathComponent("BV1xx411c7mD-1001-80-v.part")
        try Data("part".utf8).write(to: partFile)
        manager.remove("BV1xx411c7mD-1001", deleteFile: false)
        #expect(manager.item(cid: 1001) == nil)
        #expect(!FileManager.default.fileExists(atPath: partFile.path))
    }

    @Test("重名文件和超长标题不覆盖既有内容，按分 P 和剧集定位")
    func safeDestinationAndPlaybackRoute() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let temp = dir.appendingPathComponent("download.part")
        let item = DownloadItem(id: "BV111-3", bvid: "BV111", cid: 3, title: "../\n" + String(repeating: "远行", count: 100))
        try Data("old".utf8).write(to: temp)
        let first = try DownloadManager.commit(temp, for: item, in: dir)
        try Data("new".utf8).write(to: temp)
        let second = try DownloadManager.commit(temp, for: item, in: dir)
        #expect(first.deletingLastPathComponent().path == dir.path && first.lastPathComponent.utf8.count < 255)
        #expect(first != second && second.lastPathComponent.hasSuffix(" 2.mp4"))
        #expect(try Data(contentsOf: first) == Data("old".utf8))
        #expect(try Data(contentsOf: second) == Data("new".utf8))
        #expect(item.playbackCard.target == .video(bvid: "BV111") && item.playbackCard.downloadCID == 3)
        let ep = DownloadItem(id: "ep14-6", bvid: "", cid: 6, title: "Title", epID: 14, seasonID: 9)
        #expect(ep.playbackCard.target == .season(id: 9, epID: 14) && ep.playbackCard.downloadCID == 6)
    }

    @Test("暂停后立即继续，旧任务的迟到进度和合并状态不影响新任务")
    @MainActor
    func rapidResumeSerializesAccess() async throws {
        actor Session {
            var run = 0
            var running = 0
            var peak = 0
            func start() -> Int {
                run += 1
                running += 1
                peak = max(peak, running)
                return run
            }
            func end() { running -= 1 }
        }
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = Session()
        let target = dir.appendingPathComponent("output.mp4")
        let db = dir.appendingPathComponent("db.json")
        let partial = dir.appendingPathComponent("partial")
        let manager = DownloadManager(storeURL: db, partialDirectory: partial) { _, progress, stage in
            let run = await counter.start()
            if run == 1 {
                progress(1, 6)
                try? await Task.sleep(for: .seconds(3))
                progress(1024, 4096)
                stage("合并中")
                await counter.end()
                throw CancellationError()
            }
            try Data("sample".utf8).write(to: target)
            await counter.end()
            return .init(file: target, quality: "720P", bytes: 6)
        }
        manager.enqueue(bvid: "BV123", cid: 87, title: "Sample")
        await waitUntil { manager.item(cid: 87)?.received == 1 }
        manager.pause("BV123-87")
        #expect(manager.item(cid: 87)?.state == .paused)
        manager.resume("BV123-87")
        await waitUntil { manager.item(cid: 87)?.state == .done }
        #expect(await counter.peak == 1)
        #expect(manager.item(cid: 87)?.received == 6 && manager.item(cid: 87)?.qualityName == "720P")
        manager.flush()
        let restored = DownloadManager(storeURL: db, partialDirectory: partial)
        #expect(restored.localFile(cid: 87)?.url == target)
        #expect(!restored.remove("BV123-87", deleteFile: true))
        #expect(FileManager.default.fileExists(atPath: target.path))
        try FileManager.default.removeItem(at: target)
        restored.checkFiles()
        #expect(restored.item(cid: 87)?.state == .failed)
        restored.flush()
    }

    @Test("下载清单损坏时保留可恢复的分片与无关文件")
    @MainActor
    func corruptedManifestDoesNotErasePartials() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("downloads.json")
        let partial = dir.appendingPathComponent("partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let stream = partial.appendingPathComponent("BV111-3-80-1-v.part")
        let unrelated = partial.appendingPathComponent("keep.txt")
        for f in [db, stream, unrelated] { try Data("partial".utf8).write(to: f) }
        let manager = DownloadManager(storeURL: db, partialDirectory: partial)
        #expect(manager.items.isEmpty && manager.storageError != nil)
        for f in [stream, unrelated] { #expect(FileManager.default.fileExists(atPath: f.path)) }
    }

    @MainActor
    @Test("离线分 P 与番剧列表只读取同一作品的有效文件，原序号和点选项保持一致")
    func offlineSeriesDoesNotNeedOnlineMetadata() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("downloads.json")
        var entries: [DownloadItem] = []
        for n in [9, 3, 7, 1, 2] {
            let file = dir.appendingPathComponent("\(n).mp4")
            if n != 1 { try Data("sample".utf8).write(to: file) }
            let episode = n > 4
            let cid = UInt64(n)
            entries.append(.init(id: "\(episode ? "ep\(n)" : "BV1")-\(n)", bvid: "BV1", cid: cid,
                                 title: "Sample", part: "Part \(n)", state: .done, filePath: file.path,
                                 epID: episode ? cid : nil, seasonID: episode ? 12 : nil, sequence: n))
        }
        try AtomicJSONStore.save(entries, to: db)
        let store = DownloadManager(storeURL: db, partialDirectory: dir.appendingPathComponent("work"))
        let videos = store.localSeries(cid: 3)
        let episodes = store.localSeries(cid: 9)
        let video = VideoDetail(local: try #require(videos.last), series: videos)
        let season = Season(local: try #require(episodes.last), series: episodes)
        #expect(video.pages.map(\.page) == [2, 3])
        #expect(video.pages.last?.cid == video.cid && video.cid == 3)
        #expect(season.episodes.map(\.id) == [7, 9])
        #expect(SeasonDetailModel.initialEpisode(in: season, epID: 9)?.cid == 9)
        #expect(store.localSeries(cid: 1).isEmpty)
    }

    @Test("Lenient 解码器兼容混合数字/字符串/布尔类型，LossyArray 跳过损坏元素")
    func lenientAndLossyArrayDecoding() throws {
        struct Sample: Decodable {
            let a: Int
            let b: Int
            let c: Int
            let id: UInt64
            let text: String
            let flag: Bool
            let items: [Item]

            struct Item: Decodable, Equatable {
                let name: String
            }

            enum CodingKeys: String, CodingKey { case a, b, c, id, text, flag, items }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                a = container.int(.a)
                b = container.int(.b)
                c = container.int(.c)
                id = container.uint64(.id)
                text = container.string(.text)
                flag = container.bool(.flag)
                items = container.list(.items)
            }
        }

        let raw = """
        {
          "a": "42",
          "b": 3.9,
          "c": true,
          "id": "9876543210",
          "text": 12345,
          "flag": 1,
          "items": [
            {"name": "ok1"},
            {"broken": 123},
            {"name": "ok2"}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(Sample.self, from: Data(raw.utf8))
        #expect(decoded.a == 42)
        #expect(decoded.b == 3)
        #expect(decoded.c == 1)
        #expect(decoded.id == 9876543210)
        #expect(decoded.text == "12345")
        #expect(decoded.flag == true)
        #expect(decoded.items == [.init(name: "ok1"), .init(name: "ok2")])
    }

    @Test("WBI 评论接口、pagination_reply 游标、畸形评论图片容错与 AI 总结重试策略")
    func wbiCommentsAndConclusionRetryPolicy() throws {
        #expect(BiliAPI.comment.hasSuffix("/x/v2/reply/wbi/main"))
        #expect(BiliAPI.commentPaginationJSON(offset: "") == #"{"offset":""}"#)

        let pageJSON = """
        {
          "cursor": {
            "all_count": 42,
            "next": 2,
            "is_end": false,
            "pagination_reply": {"next_offset": "cursor_token_abc"}
          },
          "upper": {"mid": 100},
          "replies": [
            {
              "rpid": 999,
              "ctime": 1700000000,
              "member": {"mid": "100", "uname": "UP主", "avatar": ""},
              "content": {"message": "测试", "pictures": [{"img_src": "//i0.hdslb.com/ok.jpg"}, "bad_entry", 123]},
              "replies": [],
              "rcount": 0,
              "like": 5,
              "action": 0
            }
          ]
        }
        """
        let page = try JSONDecoder().decode(CommentPage.self, from: Data(pageJSON.utf8))
        #expect(page.nextOffset == "cursor_token_abc")
        #expect(page.replies.count == 1)
        #expect(page.replies[0].member.isUploader)
        #expect(page.replies[0].pictures == ["//i0.hdslb.com/ok.jpg"])

        #expect(BiliAPI.shouldRetryConclusionError(BiliError(message: "timeout", code: -504)))
        #expect(BiliAPI.shouldRetryConclusionError(BiliError(message: "net", code: -1)))
        #expect(BiliAPI.shouldRetryConclusionError(URLError(.timedOut)))
        #expect(!BiliAPI.shouldRetryConclusionError(BiliError(message: "no login", code: -101)))
        #expect(!BiliAPI.shouldRetryConclusionError(BiliError(message: "forbidden", code: -403)))
        #expect(!BiliAPI.shouldRetryConclusionError(BiliError(message: "not found", code: -404)))
    }
}
