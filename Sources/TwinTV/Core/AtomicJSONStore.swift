import Foundation

/// 崩溃安全的本地 JSON 读写工具：
/// - 所有写盘强制使用 `.atomic`（临时文件写入后原子替换），避免进程崩溃或断电留下半截 JSON；
/// - 读取遇到损坏文件（空文件或解码失败）时，将损坏文件备份为 `<filename>.corrupt`（最多保留 1 份，覆盖旧备份），
///   并干净地恢复到默认值，避免静默吞错或崩溃。
enum AtomicJSONStore {
    struct LoadResult<T: Sendable>: Sendable {
        let value: T
        /// 是否因文件损坏触发了备份与默认状态恢复。
        let recoveredFromCorruption: Bool
        /// 损坏文件的备份路径（`<file>.corrupt`）。
        let corruptBackupURL: URL?
    }

    static func corruptBackupURL(for url: URL) -> URL {
        URL(fileURLWithPath: url.path + ".corrupt")
    }

    /// 读取并解码 JSON。文件不存在时返回默认值；文件内容损坏时备份到 `*.corrupt`（最多保留 1 份）并恢复为默认值。
    @discardableResult
    static func load<T: Decodable & Sendable>(
        _ type: T.Type = T.self,
        from url: URL,
        default defaultValue: @autoclosure () -> T,
        decoder: JSONDecoder = JSONDecoder()
    ) -> LoadResult<T> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return LoadResult(value: defaultValue(), recoveredFromCorruption: false, corruptBackupURL: nil)
        }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                let backup = backupCorruptFile(at: url)
                return LoadResult(value: defaultValue(), recoveredFromCorruption: true, corruptBackupURL: backup)
            }
            let decoded = try decoder.decode(T.self, from: data)
            return LoadResult(value: decoded, recoveredFromCorruption: false, corruptBackupURL: nil)
        } catch {
            let backup = backupCorruptFile(at: url)
            return LoadResult(value: defaultValue(), recoveredFromCorruption: true, corruptBackupURL: backup)
        }
    }

    /// 原子写入 JSON（自动建目录 + `.atomic` 替换）。
    static func save<T: Encodable>(
        _ value: T,
        to url: URL,
        encoder: JSONEncoder = JSONEncoder()
    ) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    /// 将损坏文件移至 `<url>.corrupt`（若已有旧备份则先删除，确保最多保留 1 份）。
    @discardableResult
    static func backupCorruptFile(at url: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let backup = corruptBackupURL(for: url)
        try? fm.removeItem(at: backup)
        do {
            try fm.moveItem(at: url, to: backup)
            return backup
        } catch {
            if (try? fm.copyItem(at: url, to: backup)) != nil {
                try? fm.removeItem(at: url)
                return backup
            }
            return nil
        }
    }
}
