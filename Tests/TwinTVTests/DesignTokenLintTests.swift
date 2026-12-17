import Foundation
import Testing

/// 扫描界面源码，防止设计令牌已经覆盖的数值又被写死。
/// 只管“正好等于某一档令牌”的写法；阶梯之外的数值（10、14、6 这类）不在这里管——改它们会改变布局。
@Suite struct DesignTokenLintTests {
    /// Sources/TwinTV/UI 下的全部源文件（路径相对仓库，内容）。
    static func uiSources() throws -> [(name: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/TwinTV/UI")
        // 递归：UI 下以后分了子目录也要扫到。
        var files: [URL] = []
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker where url.pathExtension == "swift" { files.append(url) }
        }
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    @Test func 确实扫到了界面源码() throws {
        // 路径算错时上面会得到空列表，其余检查就会“空转通过”。
        #expect(try Self.uiSources().count > 30)
    }

    /// 匹配到的位置，格式 “文件:行号: 那一行”。
    static func matches(_ pattern: String) throws -> [String] {
        let regex = try Regex(pattern)
        var found: [String] = []
        for (name, text) in try uiSources() {
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.firstMatch(of: regex) != nil && !line.contains("token-lint:allow") {
                found.append("\(name):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        return found
    }

    @Test func 阶梯上的间距不写死数字() throws {
        // .padding(12) / .padding(.horizontal, 12) / spacing: 12 —— 阶梯上的每一档都有 TwinSpacing 令牌。
        // 10 和 14 是界面里用得最多的两个值，也在阶梯上（sPlus / mPlus）。
        let ladder = "(4|8|10|12|14|16|24)"
        let hits = try Self.matches(#"(\.padding\((\.[a-zA-Z]+, |\[[^\]]*\], )?|spacing: )"# + ladder + #"\)"#)
            + Self.matches(#"spacing: "# + ladder + ",")
        #expect(hits.isEmpty, "写死的阶梯间距 \(hits.count) 处，例如：\n\(hits.prefix(5).joined(separator: "\n"))")
    }

    @Test func 胶囊底色走统一样式() throws {
        // 手写 .background(某颜色, in: Capsule()) 会让“带色淡底”的深浅各处不一；统一用 .twinCapsule(样式)。
        // 设计系统自己的定义（DesignSystem.swift、TwinToast.swift）除外。
        let hits = try Self.matches(#"\.background\(.*in: Capsule\(\)\)"#)
            .filter { !$0.hasPrefix("DesignSystem.swift") && !$0.hasPrefix("TwinToast.swift") }
        #expect(hits.isEmpty, "手写的胶囊底色 \(hits.count) 处，例如：\n\(hits.prefix(5).joined(separator: "\n"))")
    }
}
