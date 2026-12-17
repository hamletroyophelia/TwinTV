import Foundation

/// B 站本地空降识别引擎：在无需外部众包服务器的情况下，直接从当前视频的弹幕与高赞/置顶评论中
/// 聚类提取「空降 / 指路 / 跳过恰饭」时间戳与广告区间，并复用原生 `SponsorBlock.VideoData` 渲染与跳过。
enum BiliLocalAirdropDetector {
    struct DanmakuSample: Sendable {
        let time: Double
        let text: String
    }

    struct CommentSample: Sendable {
        let text: String
        let likes: Int
        let isTop: Bool
    }

    private static let sponsorKeywords = [
        "恰饭", "广告", "广子", "推广", "赞助", "带货", "商单", "植入", "金主", "硬广", "软广",
    ]
    private static let introKeywords = [
        "片头", "前情", "跳过op", "op结束", "片头结束",
    ]
    private static let outroKeywords = [
        "片尾", "ed开始", "下期预告",
    ]
    private static let airdropKeywords = [
        "空降", "指路", "跳过", "正片", "指挥部", "传送门", "省流", "高能", "课代表",
    ] + sponsorKeywords + introKeywords
    private static let landingConfirmKeywords = [
        "空降成功", "感谢指挥部", "精准空降", "谢谢指挥部", "已空降", "空降完毕",
    ]

    /// 匹配 `H:MM:SS` / `MM:SS` / `M:SS`（兼容中英文冒号）或 `M分SS秒`。
    private static let colonTimeRegex = try! NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})\s*[:：]\s*(\d{2})(?:\s*[:：]\s*(\d{2}))?(?!\d)"#)
    private static let chineseTimeRegex = try! NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})\s*分\s*(\d{1,2})\s*秒?"#)
    private static let rangeRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(\d{1,2}\s*[:：]\s*\d{2}(?:\s*[:：]\s*\d{2})?)\s*(?:[-~～—–]|到|至)\s*(\d{1,2}\s*[:：]\s*\d{2}(?:\s*[:：]\s*\d{2})?)(?!\d)"#
    )

    /// 便捷入口：直接接收 B 站弹幕模型与评论模型。
    static func detect(
        danmaku: [DanmakuItem],
        comments: [Comment],
        duration: Double? = nil
    ) -> SponsorBlock.VideoData {
        let dmSamples = danmaku.map { DanmakuSample(time: Double($0.time), text: $0.text) }
        let cmtSamples = comments.map { CommentSample(text: $0.message, likes: $0.like, isTop: $0.top) }
        return detect(danmaku: dmSamples, comments: cmtSamples, duration: duration)
    }

    /// 核心纯函数：从弹幕与评论样本中识别广告/片头跳过区间与高能空降点。
    static func detect(
        danmaku: [DanmakuSample],
        comments: [CommentSample],
        duration: Double? = nil
    ) -> SponsorBlock.VideoData {
        let maxTime = (duration ?? 0) > 10 ? duration! : 86_400.0
        var rawSegments: [(category: SponsorBlock.Category, from: Double, to: Double, weight: Double)] = []

        struct Vote {
            var sendTime: Double?
            var targetTime: Double
            var isSponsor: Bool
            var isIntro: Bool
            var weight: Double
        }
        var votes: [Vote] = []
        var confirmTimes: [Double] = []

        // 1. 扫描弹幕：收集空降投票、显式广告区间、以及“空降成功”落地确认信号。
        for dm in danmaku where !dm.text.isEmpty {
            let lower = dm.text.lowercased()
            if containsAny(lower, landingConfirmKeywords) {
                confirmTimes.append(dm.time)
            }
            guard containsAny(lower, airdropKeywords) else { continue }
            let isSponsor = containsAny(lower, sponsorKeywords)
            let isIntro = containsAny(lower, introKeywords)
            let isOutro = containsAny(lower, outroKeywords)

            let ranges = extractRanges(from: dm.text, maxTime: maxTime)
            if !ranges.isEmpty {
                let category: SponsorBlock.Category = isSponsor ? .sponsor : (isOutro ? .outro : .intro)
                for (start, end) in ranges where end - start >= 8 && end - start <= 360 {
                    rawSegments.append((category, start, end, 1.2))
                }
                continue
            }

            for target in extractTimestamps(from: dm.text, maxTime: maxTime) {
                let delta = target - dm.time
                guard delta >= 8, delta <= 360 else { continue }
                votes.append(Vote(
                    sendTime: dm.time,
                    targetTime: target,
                    isSponsor: isSponsor,
                    isIntro: isIntro,
                    weight: 1.0))
            }
        }

        // 2. 扫描高赞 / 置顶评论：优先提取显式区间（如“02:10-03:45 恰饭”），其次提取单点空降坐标。
        for comment in comments where !comment.text.isEmpty {
            let commentWeight = 1.5
                + min(3.0, log10(Double(max(1, comment.likes))) * 0.8)
                + (comment.isTop ? 1.5 : 0.0)
            let lines = comment.text.components(separatedBy: .newlines)
            for line in lines where !line.isEmpty {
                let lower = line.lowercased()
                guard containsAny(lower, airdropKeywords) else { continue }
                let isSponsor = containsAny(lower, sponsorKeywords)
                let isIntro = containsAny(lower, introKeywords)
                let isOutro = containsAny(lower, outroKeywords)

                let ranges = extractRanges(from: line, maxTime: maxTime)
                if !ranges.isEmpty {
                    let category: SponsorBlock.Category = isSponsor ? .sponsor : (isOutro ? .outro : .intro)
                    for (start, end) in ranges where end - start >= 8 && end - start <= 360 {
                        rawSegments.append((category, start, end, commentWeight))
                    }
                    continue
                }

                for target in extractTimestamps(from: line, maxTime: maxTime) where target >= 10 {
                    votes.append(Vote(
                        sendTime: nil,
                        targetTime: target,
                        isSponsor: isSponsor,
                        isIntro: isIntro,
                        weight: commentWeight))
                }
            }
        }

        // 3. 按目标时间点（±4 秒窗口）聚类投票，并叠加“空降成功”落地弹幕加成。
        struct Cluster {
            var targetSum: Double
            var weightSum: Double
            var sendTimes: [Double]
            var sponsorWeight: Double
            var introWeight: Double
            var count: Int

            var targetTime: Double { targetSum / max(0.001, weightSum) }
        }

        var clusters: [Cluster] = []
        for vote in votes.sorted(by: { $0.targetTime < $1.targetTime }) {
            if let idx = clusters.lastIndex(where: { abs($0.targetTime - vote.targetTime) <= 4.0 }) {
                clusters[idx].targetSum += vote.targetTime * vote.weight
                clusters[idx].weightSum += vote.weight
                if let send = vote.sendTime { clusters[idx].sendTimes.append(send) }
                if vote.isSponsor { clusters[idx].sponsorWeight += vote.weight }
                if vote.isIntro { clusters[idx].introWeight += vote.weight }
                clusters[idx].count += 1
            } else {
                clusters.append(Cluster(
                    targetSum: vote.targetTime * vote.weight,
                    weightSum: vote.weight,
                    sendTimes: vote.sendTime.map { [$0] } ?? [],
                    sponsorWeight: vote.isSponsor ? vote.weight : 0,
                    introWeight: vote.isIntro ? vote.weight : 0,
                    count: 1))
            }
        }

        var bestHighlight: (time: Double, score: Double)?
        for i in clusters.indices {
            let target = clusters[i].targetTime
            let confirms = confirmTimes.filter { abs($0 - target) <= 6.0 }.count
            let effectiveScore = clusters[i].weightSum + (confirms > 0 ? min(2.5, Double(confirms) * 1.2) : 0)
            guard effectiveScore >= 2.0 else { continue }

            // 若有弹幕起跳时间，生成可跳过的广告/片头片段。
            if !clusters[i].sendTimes.isEmpty {
                let sortedSends = clusters[i].sendTimes.sorted()
                // 取较早的 25% 分位作为起点，避免单条异常早发弹幕拉长区间。
                let startIdx = min(sortedSends.count - 1, sortedSends.count / 4)
                let start = max(0, sortedSends[startIdx] - 1.0)
                if target - start >= 8 && target - start <= 360 {
                    let isSponsor = clusters[i].sponsorWeight >= clusters[i].introWeight
                        && (clusters[i].sponsorWeight > 0 || start >= 15)
                    let category: SponsorBlock.Category = isSponsor ? .sponsor : .intro
                    rawSegments.append((category, category == .intro && start < 12 ? 0 : start, target, effectiveScore))
                }
            }

            if target >= 15 {
                if bestHighlight == nil || effectiveScore > bestHighlight!.score {
                    bestHighlight = (target, effectiveScore)
                }
            }
        }

        // 4. 合并重叠区间，按时间排序，输出标准 `SponsorBlock.VideoData`。
        let merged = mergeSegments(rawSegments)
        let highlight = bestHighlight.map {
            SponsorBlock.Highlight(time: $0.time.rounded(), title: "弹幕/评论空降点")
        }
        return SponsorBlock.VideoData(segments: merged, highlight: highlight)
    }

    // MARK: - 时间戳解析

    static func parseTimestamp(_ text: String) -> Double? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = colonTimeRegex.firstMatch(in: text, range: range) {
            let p1 = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let p2 = Int(ns.substring(with: m.range(at: 2))) ?? 0
            if m.range(at: 3).location != NSNotFound {
                let p3 = Int(ns.substring(with: m.range(at: 3))) ?? 0
                guard p2 < 60, p3 < 60 else { return nil }
                return Double(p1 * 3600 + p2 * 60 + p3)
            }
            guard p2 < 60 else { return nil }
            return Double(p1 * 60 + p2)
        }
        if let m = chineseTimeRegex.firstMatch(in: text, range: range) {
            let minVal = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let secVal = Int(ns.substring(with: m.range(at: 2))) ?? 0
            guard secVal < 60 else { return nil }
            return Double(minVal * 60 + secVal)
        }
        return nil
    }

    private static func extractRanges(from text: String, maxTime: Double) -> [(Double, Double)] {
        let ns = text as NSString
        let matches = rangeRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [(Double, Double)] = []
        for m in matches {
            let s1 = ns.substring(with: m.range(at: 1))
            let s2 = ns.substring(with: m.range(at: 2))
            if let t1 = parseTimestamp(s1), let t2 = parseTimestamp(s2), t2 > t1, t2 <= maxTime {
                out.append((t1, t2))
            }
        }
        return out
    }

    private static func extractTimestamps(from text: String, maxTime: Double) -> [Double] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var out: [Double] = []
        for m in colonTimeRegex.matches(in: text, range: full) {
            if let t = parseTimestamp(ns.substring(with: m.range)), t > 0, t <= maxTime {
                out.append(t)
            }
        }
        for m in chineseTimeRegex.matches(in: text, range: full) {
            if let t = parseTimestamp(ns.substring(with: m.range)), t > 0, t <= maxTime {
                out.append(t)
            }
        }
        return out
    }

    private static func containsAny(_ lowercased: String, _ keywords: [String]) -> Bool {
        keywords.contains { lowercased.contains($0) }
    }

    private static func mergeSegments(
        _ raw: [(category: SponsorBlock.Category, from: Double, to: Double, weight: Double)]
    ) -> [SponsorBlock.Segment] {
        let valid = raw.filter { $0.weight >= 1.5 && $0.to > $0.from }
            .sorted { $0.from < $1.from }
        var out: [SponsorBlock.Segment] = []
        for entry in valid {
            if let last = out.last, last.category == entry.category, entry.from <= last.to + 4.0 {
                out[out.count - 1] = SponsorBlock.Segment(
                    category: last.category,
                    from: last.from,
                    to: max(last.to, entry.to))
            } else {
                out.append(SponsorBlock.Segment(
                    category: entry.category,
                    from: entry.from.rounded(),
                    to: entry.to.rounded()))
            }
        }
        return out
    }
}
