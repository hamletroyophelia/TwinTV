import Foundation

enum ResourcePaths {
    /// A command-line run, preview or test must never open or clean the installed app's files.
    static let storageIdentifier: String = {
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app", let id = bundle.bundleIdentifier else {
            return "com.wiliwili.mac.development"
        }
        return id
    }()

    /// 仅供未打包的 swift run 和 SwiftPM 测试。安装后的 App 只使用签名资源。
    static let development: URL? = {
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        #else
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        #endif
        let url = root.appendingPathComponent("Support", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()
}
