import Foundation

/// 多语言文案，直接读取 wiliwili 自带的 `resources/i18n/<语言>/*.json`，键名格式与 borealis 一致：
/// `"wiliwili/home/rcmd/tab"` 表示 `wiliwili.json` 里 home → rcmd → tab。找不到时回退到 en-US，再回退到键名。
///
/// 资源位置：打包后的 App 在 `Contents/Resources/i18n`（由 `build.sh` 从 wiliwili 复制）；
/// 开发时 `swift run` 找不到它，就回退到仓库里的 `Support/wiliwili/i18n`。
final class I18n: @unchecked Sendable {
    // 只在 init 里写入，之后只读；文件缓存由 lock 保护。
    static let shared = I18n()

    private let root: URL?
    private let locale: String
    private let lock = NSLock()
    private var files: [String: [String: Any]] = [:]

    private init() {
        let fm = FileManager.default
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("i18n")
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // Core
            .deletingLastPathComponent()  // TwinTV
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // TwinTV 包
            .appendingPathComponent("Support/wiliwili/i18n")
        if let bundled, fm.fileExists(atPath: bundled.path) {
            root = bundled
        } else if fm.fileExists(atPath: repo.path) {
            root = repo
        } else {
            root = nil
        }
        locale = Self.preferredLocale()
    }

    /// 把系统首选语言映射到 wiliwili 的语言目录名。
    private static func preferredLocale() -> String {
        let preferred = Locale.preferredLanguages.first ?? "zh-Hans"
        if preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW") || preferred.hasPrefix("zh-HK") {
            return "zh-Hant"
        }
        if preferred.hasPrefix("zh") { return "zh-Hans" }
        if preferred.hasPrefix("ja") { return "ja" }
        if preferred.hasPrefix("ko") { return "ko" }
        if preferred.hasPrefix("it") { return "it" }
        return "en-US"
    }

    /// 查过的文案。界面每次重绘都会调用 tr()，不缓存的话每次都要拆键名、逐层查字典。
    private var resolved: [String: String] = [:]

    func string(_ key: String) -> String {
        lock.lock()
        if let hit = resolved[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let value = lookup(locale, key) ?? lookup("en-US", key) ?? key
        lock.lock()
        resolved[key] = value
        lock.unlock()
        return value
    }

    private func lookup(_ locale: String, _ key: String) -> String? {
        let parts = key.split(separator: "/").map(String.init)
        guard parts.count >= 2, let file = loadFile(locale, parts[0]) else { return nil }
        var node: Any = file
        for part in parts.dropFirst() {
            guard let dict = node as? [String: Any], let next = dict[part] else { return nil }
            node = next
        }
        return node as? String
    }

    private func loadFile(_ locale: String, _ name: String) -> [String: Any]? {
        let cacheKey = locale + "/" + name
        lock.lock()
        defer { lock.unlock() }
        if let cached = files[cacheKey] { return cached }
        guard let root,
            let data = try? Data(contentsOf: root.appendingPathComponent(locale).appendingPathComponent(name + ".json")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        files[cacheKey] = json
        return json
    }
}

/// 取 wiliwili 文案的简写，对应上游的 `"..."_i18n`。
func tr(_ key: String) -> String { I18n.shared.string(key) }
