import Synchronization
import Foundation

/// 弹幕屏蔽词（关键词 / 正则）与合并重复弹幕（参考 PiliPlus “合并弹幕”）。
/// 规则文本每行一条；用 / 包起来的是正则，例如 /^[哈h]{4,}$/。点播与直播共用。
enum DanmakuFilter {
    struct Rules: Sendable {
        var keywords: [String] = []
        var regexes: [NSRegularExpression] = []
        var isEmpty: Bool { keywords.isEmpty && regexes.isEmpty }
        /// 规则的内容（用来判断屏蔽词有没有变）。
        var signature: String { (keywords + regexes.map { "/" + $0.pattern + "/" }).joined(separator: "\n") }

        init(text: String = "") {
            for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) })
            where !line.isEmpty {
                if line.count > 2, line.hasPrefix("/"), line.hasSuffix("/"),
                    let re = try? NSRegularExpression(pattern: String(line.dropFirst().dropLast()), options: [.caseInsensitive])
                {
                    regexes.append(re)
                } else {
                    keywords.append(line.lowercased())
                }
            }
        }

        /// 当前设置里的规则。按原文缓存：屏蔽词没变时不再重新拆分、编译正则。
        static func current() -> Rules {
            let text = UserDefaults.standard.string(forKey: DanmakuSettings.Key.blockWords) ?? ""
            return cache.withLock { cached in
                if let cached, cached.text == text { return cached.rules }
                let rules = Rules(text: text)
                cached = (text, rules)
                return rules
            }
        }

        private static let cache = Mutex<(text: String, rules: Rules)?>(nil)

        func blocks(_ text: String) -> Bool {
            if isEmpty { return false }
            let lower = text.lowercased()
            if keywords.contains(where: { lower.contains($0) }) { return true }
            let range = NSRange(text.startIndex..., in: text)
            return regexes.contains { $0.firstMatch(in: text, range: range) != nil }
        }
    }

    /// 屏蔽规则缓存：设置文本没变时不重新编译正则（直播每条弹幕都要判断）。
    @MainActor private static var cache: (text: String, rules: Rules) = ("", Rules())
    @MainActor static func cachedRules() -> Rules {
        let text = UserDefaults.standard.string(forKey: DanmakuSettings.Key.blockWords) ?? ""
        if text != cache.text { cache = (text, Rules(text: text)) }
        return cache.rules
    }

    /// 合并：同样内容在 window 秒内重复出现的只保留第一条，正文后加“×N”。
    static func merge(_ items: [DanmakuItem], window: Double = 10) -> [DanmakuItem] {
        let sorted = items.sorted { $0.time < $1.time }
        var result: [DanmakuItem] = []
        var counts: [Int] = []
        var lastIndex: [String: Int] = [:]
        for item in sorted {
            let key = normalize(item.text)
            if let i = lastIndex[key], item.time - result[i].time <= window {
                counts[i] += 1
                continue
            }
            lastIndex[key] = result.count
            result.append(item)
            counts.append(1)
        }
        return result.enumerated().map { i, item in counts[i] > 1 ? item.with(text: "\(item.text) ×\(counts[i])") : item }
    }

    /// 比较用：去掉空白与末尾重复标点，大小写不敏感。
    /// 把一个词加进屏蔽词文本（每行一条）；已经有了或是空白就原样返回。
    static func appending(blockWord: String, to text: String) -> String {
        let word = blockWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return text }
        let lines = text.components(separatedBy: .newlines)
        if lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == word }) { return text }
        return text.isEmpty ? word : text + "\n" + word
    }

    /// 合并重复后的弹幕显示成“原文 ×N”：取回原文。
    static func originalText(_ text: String) -> String {
        guard let range = text.range(of: #" ×\d+$"#, options: .regularExpression) else { return text }
        return String(text[..<range.lowerBound])
    }

    /// 屏蔽这条弹幕的内容（加进“设置 › 弹幕 › 屏蔽词”）。
    static func block(_ text: String) {
        let d = UserDefaults.standard
        let current = d.string(forKey: DanmakuSettings.Key.blockWords) ?? ""
        d.set(appending(blockWord: originalText(text), to: current), forKey: DanmakuSettings.Key.blockWords)
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }.trimmingCharacters(in: CharacterSet(charactersIn: "!！?？~～.。"))
    }
}
