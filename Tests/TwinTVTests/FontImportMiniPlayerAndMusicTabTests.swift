import Foundation
import Testing
@testable import TwinTV

@Suite("字体文件导入、音乐独立页导航与预加载测试")
struct FontImportMiniPlayerAndMusicTabTests {
    @Test("FontSettings 支持校验格式、导入复制到指定目录、列举与移除")
    func fontImportAndRemoveLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-fonts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let badFile = dir.appendingPathComponent("readme.txt")
        try Data("not a font".utf8).write(to: badFile)
        #expect(throws: Error.self) {
            _ = try FontSettings.importFontFile(from: badFile, into: dir.appendingPathComponent("dest"))
        }

        let sourceFont = dir.appendingPathComponent("CustomDemo.ttf")
        try Data("dummy-ttf".utf8).write(to: sourceFont)
        let destDir = dir.appendingPathComponent("dest", isDirectory: true)

        let imported = try FontSettings.importFontFile(from: sourceFont, into: destDir)
        #expect(imported.id == "CustomDemo.ttf")
        #expect(FileManager.default.fileExists(atPath: imported.url.path))

        let listed = FontSettings.registerImportedFonts(in: destDir)
        #expect(listed.map(\.id) == ["CustomDemo.ttf"])

        FontSettings.removeImportedFont(imported)
        #expect(!FileManager.default.fileExists(atPath: imported.url.path))
    }

    @Test("MainView.resolveNavigation 支持独立音乐空间页面导航")
    @MainActor
    func musicNavigationRouting() {
        #expect(MainView.resolveNavigation("music", bilibiliOn: true, youtubeOn: true) == .section(.music))
        #expect(MainView.resolveNavigation("music", bilibiliOn: true, youtubeOn: false) == .section(.music))
        #expect(MainView.resolveNavigation("music", bilibiliOn: false, youtubeOn: true) == .section(.music))
        #expect(MainView.resolveNavigation("music", bilibiliOn: false, youtubeOn: false) == nil)
    }
}
