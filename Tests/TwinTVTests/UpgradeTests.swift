import Foundation
import Testing
@testable import TwinTV

/// Actual 0.3 schemas are kept explicit, so a change to the new encoders cannot also change the fixtures.
@MainActor
struct UpgradeTests {
    @Test func oldQueueDownloadsBookmarksAndPartialsSurviveTwoRestarts() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let partials = base.appendingPathComponent("downloads-partial")
        try fm.createDirectory(at: partials, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let queue = base.appendingPathComponent("play-queue.json")
        let records = base.appendingPathComponent("downloads.json")
        let bookmarks = base.appendingPathComponent("bookmarks.json")
        let partial = partials.appendingPathComponent("BV1xx411c7mD-100-16-7-v.part")
        let oldQueue = #"""
        {"items":[{"id":"bv:BV1xx411c7mD","kind":{"bilibiliVideo":{"bvid":"BV1xx411c7mD"}},"title":"A","author":"Test","coverURL":"","durationText":"00:10"},
                  {"id":"yt:xyz_ABC-123","kind":{"youtube":{"id":"xyz_ABC-123"}},"title":"B","author":"Test","coverURL":"","durationText":"00:12"}],
         "currentID":"bv:BV1xx411c7mD"}
        """#
        let oldDownloads = #"""
        [{"id":"BV1xx411c7mD-100","bvid":"BV1xx411c7mD","cid":100,"title":"A","part":"1","author":"Test","cover":"",
          "state":"downloading","received":3,"total":35,"qualityName":"360P","filePath":"","error":"","added":10}]
        """#
        let oldMarks = #"""
        [{"id":"test","videoKey":"bv:BV1xx411c7mD","title":"A","timeSeconds":6,"note":"upgrade","createdAt":10}]
        """#
        try Data(oldQueue.utf8).write(to: queue)
        try Data(oldDownloads.utf8).write(to: records)
        try Data(oldMarks.utf8).write(to: bookmarks)
        try Data("abc".utf8).write(to: partial)
        for _ in 0..<2 {
            let restored = PlayQueueStore(storageURL: queue)
            #expect(restored.items.map(\.title) == ["A", "B"])
            #expect(restored.currentID == "bv:BV1xx411c7mD")
            restored.retrySave()
            #expect(restored.saveError == nil)
            let files = DownloadManager(storeURL: records, partialDirectory: partials)
            #expect(files.items.first?.state == .paused)
            #expect(files.items.first?.received == 3)
            #expect(try Data(contentsOf: partial) == Data("abc".utf8))
            #expect(files.storageError == nil)
            let marks = BookmarkStore(storageURL: bookmarks)
            #expect(marks.bookmarks(for: "bv:BV1xx411c7mD").first?.timeSeconds == 6)
            #expect(marks.all.first?.note == "upgrade")
        }
    }

    @Test func missingLocalMediaDoesNotFallBackToTheNetwork() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = DownloadManager(storeURL: base.appendingPathComponent("downloads.json"), partialDirectory: base)
        defer { try? fm.removeItem(at: base) }
        let video = VideoDetailModel(bvid: "BV1xx411c7mD", downloadCID: 10, downloads: files)
        let season = SeasonDetailModel(seasonID: 13, downloadCID: 14, downloads: files)
        video.load()
        season.load()
        #expect(video.error != nil && season.error != nil)
        #expect(video.player.activeTaskCount == 0 && season.player.activeTaskCount == 0)
        #expect(video.player.lastRequest == nil && season.player.lastRequest == nil)
        video.close()
        season.close()
    }
}
