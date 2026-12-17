import Foundation

/// 数字与时间的显示格式，移植自 wiliwili `utils/number_helper.cpp`，规则与上游一致。
enum TwinFormat {
    /// 1102 → 1102；11022 → 1.1万；10022 → 1万；超过 1 亿用“亿”。（上游 `num2w`）
    static func num2w(_ value: Int) -> String {
        var t = max(value, 0)
        if t < 10000 { return String(t) }
        if t < 100_000_000 {
            t = (t / 100 + 5) / 10
            if t % 10 == 0 { return "\(t / 10)万" }
            return "\(t / 10).\(t % 10)万"
        }
        t = (t / 1_000_000 + 5) / 10
        return "\(t / 10).\(t % 10)亿"
    }

    /// 秒数 → `MM:SS` 或 `HH:MM:SS`。（上游 `sec2Time`）
    static func sec2Time(_ seconds: Int) -> String {
        let t = max(seconds, 0)
        let hour = t / 3600, minute = t / 60 % 60, sec = t % 60
        if hour == 0 { return String(format: "%02d:%02d", minute, sec) }
        return String(format: "%02d:%02d:%02d", hour, minute, sec)
    }

    /// 发布时间的相对显示（上游 `sec2date`）：
    /// 不到 1 分钟“刚刚”，不到 1 小时“N分钟前”，不到 1 天“N小时前”，不到 2 天“昨天”，
    /// 今年内 `M-D`，其余 `YYYY-M-D`。
    static func sec2date(_ timestamp: Int, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let calendar = Calendar.current
        let cur = calendar.dateComponents([.year, .month, .day], from: now)
        let t = calendar.dateComponents([.year, .month, .day], from: date)
        let curTime = Int(now.timeIntervalSince1970)

        if cur.year != t.year || timestamp > curTime {
            return "\(t.year ?? 0)-\(t.month ?? 0)-\(t.day ?? 0)"
        }
        let inter = curTime - timestamp
        if cur.month != t.month || abs((cur.day ?? 0) - (t.day ?? 0)) >= 2 {
            return "\(t.month ?? 0)-\(t.day ?? 0)"
        } else if inter > 86400 {
            return "昨天"
        } else if inter > 3600 {
            return "\(inter / 3600)小时前"
        } else if inter > 60 {
            return "\(inter / 60)分钟前"
        }
        return "刚刚"
    }
}

/// B 站图片的缩放后缀，对应上游 `ImageHelper`。
///
/// 上游的横版封面是 `@256w_144h_1c`（主机屏幕的卡片尺寸）；Mac 是 Retina 屏、卡片更宽，
/// 这里请求 2.5 倍尺寸，避免封面发糊。macOS 原生支持 WebP。
enum BiliImage {
    static let horizontalExt = "@672w_378h_1c.webp"
    static let faceExt = "@128w_128h_1c_1s.webp"

    static func url(_ raw: String, _ ext: String) -> URL? {
        guard !raw.isEmpty else { return nil }
        var s = raw
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        return URL(string: s + ext)
    }
}
