import Foundation

/// B 站接口同一字段的类型并不稳定（数字有时是字符串、对象有时是 null）。
/// 上游用 nlohmann::json 的 `contains`/`is_null` 逐个判断；这里统一成“取不到就用默认值”的读取方法。
extension KeyedDecodingContainer {
    func int(_ key: Key, default value: Int = 0) -> Int {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let s = try? decodeIfPresent(String.self, forKey: key), let v = Int(s) { return v }
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b ? 1 : 0 }
        return value
    }

    func uint64(_ key: Key) -> UInt64 {
        if let v = try? decodeIfPresent(UInt64.self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key), let v = UInt64(s) { return v }
        return 0
    }

    func string(_ key: Key) -> String {
        if let v = try? decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        return ""
    }

    func bool(_ key: Key) -> Bool {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        return int(key) != 0
    }

    func value<T: Decodable>(_ key: Key, default value: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? value
    }
}

/// 解码时跳过无法解析的元素，而不是让整个列表失败。
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var result: [Element] = []
        while !c.isAtEnd {
            if let e = try? c.decode(Element.self) {
                result.append(e)
            } else {
                _ = try? c.decode(Skip.self)
            }
        }
        elements = result
    }

    private struct Skip: Decodable {}
}

extension KeyedDecodingContainer {
    func list<T: Decodable>(_ key: Key) -> [T] {
        (try? decodeIfPresent(LossyArray<T>.self, forKey: key))?.elements ?? []
    }
}
