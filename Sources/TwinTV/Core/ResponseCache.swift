import Foundation

/// 轻量级内存响应缓存：带容量上限（LRU 淘汰）、TTL 过期与前缀失效，供只读元数据接口按需启用。
actor ResponseCache {
    private struct Entry {
        let data: Data
        let expiresAt: Date
        var lastAccessed: UInt64
    }

    let maxEntries: Int
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    private var accessCounter: UInt64 = 0

    init(maxEntries: Int = 256, now: @escaping @Sendable () -> Date = { Date() }) {
        self.maxEntries = max(1, maxEntries)
        self.now = now
    }

    /// 读取未过期的缓存响应；命中时刷新 LRU 访问序，过期则立即移除并返回 nil。
    func get(_ key: String) -> Data? {
        guard var entry = entries[key] else { return nil }
        if entry.expiresAt <= now() {
            entries.removeValue(forKey: key)
            return nil
        }
        accessCounter &+= 1
        entry.lastAccessed = accessCounter
        entries[key] = entry
        return entry.data
    }

    /// 写入缓存响应；`ttl <= 0` 时不缓存并清理旧条目，超容量时优先清理过期条目再按 LRU 淘汰。
    func set(_ key: String, data: Data, ttl: TimeInterval) {
        guard ttl > 0 else {
            entries.removeValue(forKey: key)
            return
        }
        let current = now()
        if entries[key] == nil, entries.count >= maxEntries {
            pruneExpired(at: current)
            while entries.count >= maxEntries {
                if let oldestKey = entries.min(by: { $0.value.lastAccessed < $1.value.lastAccessed })?.key {
                    entries.removeValue(forKey: oldestKey)
                } else {
                    break
                }
            }
        }
        accessCounter &+= 1
        entries[key] = Entry(
            data: data,
            expiresAt: current.addingTimeInterval(ttl),
            lastAccessed: accessCounter
        )
    }

    /// 失效单条缓存。
    func invalidate(key: String) {
        entries.removeValue(forKey: key)
    }

    /// 按前缀批量失效缓存（例如按接口 URL 前缀失效）。
    func invalidate(prefix: String) {
        guard !prefix.isEmpty else { return }
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }

    /// 清空全部缓存。
    func clear() {
        entries.removeAll()
    }

    /// 当前未过期的有效缓存条数。
    var count: Int {
        pruneExpired(at: now())
        return entries.count
    }

    private func pruneExpired(at current: Date) {
        entries = entries.filter { $0.value.expiresAt > current }
    }

    /// 生成规范化缓存键：以 `url` 为前缀（方便 `invalidate(prefix:)`），参数按 key/value 排序，并隔离账号作用域。
    nonisolated static func cacheKey(
        url: String,
        parameters: [(String, String)] = [],
        scope: String = ""
    ) -> String {
        let sorted = parameters
            .sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
        let base = sorted.isEmpty ? url : "\(url)?\(sorted)"
        return scope.isEmpty ? base : "\(base)#scope=\(scope)"
    }
}
