import Foundation
import Translation

/// 字幕翻译：用系统自带的“翻译”框架（本机离线模型），把外语 CC 字幕翻成系统首选语言，
/// 另外提供一条“双语”字幕轨（原文 + 译文）。只用已下载到本机的语言包；语言包在设置里下载。
///
/// 不阻塞起播：播放前只检查语言包、登记两条“待翻译”字幕轨；字幕按 30 秒一段提供给播放器，
/// 播放器请求哪一段就先翻哪一段，其余在后台依次翻完（见 `SubtitleTranslationJob`）。
/// 翻译前把被切碎的字幕行按句子合并（AI 字幕常把一句话切成好几行），译文更通顺。
enum SubtitleTranslator {
    static let enabledKey = "subtitle.translate"
    static let bilingualKey = "subtitle.bilingual"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true, bilingualKey: true])
    }

    /// 目标语言：系统首选语言（例如简体中文）。
    static var targetLanguage: Locale.Language { Locale.Language(identifier: Locale.preferredLanguages.first ?? "zh-Hans") }

    /// 在原有字幕后追加双语字幕轨：
    /// 1. 若视频本身同时包含中文与外语原生字幕，自动合成原生双语轨（无需下载离线翻译包，全 macOS 15+ 可用）；
    /// 2. 若缺少目标语言字幕且本机已安装系统离线翻译包，追加“系统翻译”与“双语”按需翻译轨。
    static func addTranslations(to tracks: [SubtitleTrack]) async -> [SubtitleTrack] {
        var result = addNativeBilingual(to: tracks)
        guard UserDefaults.standard.bool(forKey: enabledKey), #available(macOS 26, *) else { return result }
        let target = targetLanguage
        // 已经有目标语言（例如中文）字幕时不需要再调系统翻译。
        if tracks.contains(where: { sameLanguage($0.language, target) }) { return result }
        // 优先英文（B 站 AI 字幕最常见），否则第一条。
        guard let source = tracks.first(where: { $0.language.hasPrefix("en") }) ?? tracks.first,
            !source.lines.isEmpty
        else { return result }
        let sourceLanguage = Locale.Language(identifier: source.language)
        let status = await LanguageAvailability().status(from: sourceLanguage, to: target)
        guard status == .installed else { return result }

        let job = SubtitleTranslationJob(source: source, from: sourceLanguage, to: target)
        let targetName = Locale.current.localizedString(forLanguageCode: target.languageCode?.identifier ?? "") ?? "译文"
        result.append(SubtitleTrack(
            name: "\(targetName)（系统翻译）", language: target.minimalIdentifier, lines: source.lines,
            translation: .init(job: job, bilingual: false)))
        if UserDefaults.standard.bool(forKey: bilingualKey) {
            result.append(SubtitleTrack(
                name: "双语（\(source.name) + \(targetName)）", language: target.minimalIdentifier + "-x-bilingual",
                lines: source.lines, translation: .init(job: job, bilingual: true)))
        }
        return result
    }

    /// 若同时存在目标语言（如中文）与外语原生字幕，自动时间对齐合成一条原生双语字幕轨。
    static func addNativeBilingual(
        to tracks: [SubtitleTrack],
        bilingualEnabled: Bool = UserDefaults.standard.bool(forKey: bilingualKey),
        target: Locale.Language = targetLanguage
    ) -> [SubtitleTrack] {
        guard bilingualEnabled, tracks.count >= 2 else { return tracks }
        guard !tracks.contains(where: { $0.language.contains("-x-bilingual") }) else { return tracks }
        guard let nativeTarget = tracks.first(where: { sameLanguage($0.language, target) && !$0.lines.isEmpty }),
              let foreign = tracks.first(where: { !sameLanguage($0.language, target) && !$0.lines.isEmpty })
        else { return tracks }
        var out = tracks
        out.append(LyricsDocument.mergeBilingualTrack(primary: foreign, secondary: nativeTarget))
        return out
    }

    static func sameLanguage(_ code: String, _ target: Locale.Language) -> Bool {
        Locale.Language(identifier: code).languageCode == target.languageCode
    }
}

/// 一条字幕的翻译任务（译文轨与双语轨共用）。
///
/// - 字幕行先按句子合并成“句组”：上一行没有句末标点、间隔不超过 0.6 秒、整组不超过 7 秒且不超过 4 行时并入；
/// - `vtt(segment:)` 只翻该段需要的句组（优先），第一次调用后在后台把剩下的依次翻完；
/// - 译文缓存在内存里，同一视频切换清晰度、重开字幕都不再重复翻译。
actor SubtitleTranslationJob {
    struct Group {
        var from: Double
        var to: Double
        var text: String
    }

    static let segmentDuration = 30.0

    let groups: [Group]
    private let source: Locale.Language
    private let target: Locale.Language
    private let translator: (@Sendable ([(Int, String)]) async -> [(Int, String)])?
    private var translated: [Int: String] = [:]
    private var backgroundTask: Task<Void, Never>?
    private var cancelled = false

    var isCancelled: Bool { cancelled }

    init(
        source track: SubtitleTrack, from: Locale.Language, to: Locale.Language,
        translator: (@Sendable ([(Int, String)]) async -> [(Int, String)])? = nil
    ) {
        source = from
        target = to
        self.translator = translator
        let joiner = ["ja", "zh"].contains(from.languageCode?.identifier ?? "") ? "" : " "
        var groups: [Group] = []
        var count = 0
        for line in track.lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if var last = groups.last, count < 4, line.from - last.to <= 0.6, line.to - last.from <= 7,
                !Self.endsSentence(last.text)
            {
                last.text += joiner + text
                last.to = max(last.to, line.to)
                groups[groups.count - 1] = last
                count += 1
            } else {
                groups.append(Group(from: line.from, to: line.to, text: text))
                count = 1
            }
        }
        self.groups = groups
    }

    private static func endsSentence(_ s: String) -> Bool {
        guard let c = s.last else { return true }
        return ".?!。？！…♪)]）」".contains(c)
    }

    /// 段数（按最后一句的结束时间）。
    nonisolated var segmentCount: Int {
        max(1, Int(((groups.last?.to ?? 0) / Self.segmentDuration).rounded(.up)))
    }

    /// 第 `segment` 段的 WebVTT（开始时间落在该段内的句组）。
    func vtt(segment: Int, bilingual: Bool, mediaStart: Double) async -> String {
        let lo = Double(segment) * Self.segmentDuration, hi = lo + Self.segmentDuration
        let indices = groups.indices.filter { groups[$0].from >= lo && groups[$0].from < hi }
        await translate(indices)
        startBackground(after: indices.last ?? 0)
        var cues: [(Double, Double, String)] = []
        for i in indices {
            let g = groups[i]
            let t = translated[i] ?? g.text
            cues.append((g.from, g.to, bilingual ? g.text + "\n" + t : t))
        }
        return WebVTT.encode(
            SubtitleTrack(name: "", language: "", lines: cues.map { ($0.0, $0.1, $0.2) }), mediaStart: mediaStart)
    }

    /// 取消后台翻译：关闭播放页或切换视频时调用，避免后台继续占用 CPU / 神经网络引擎翻译已关闭视频的字幕。
    func cancel() {
        cancelled = true
        backgroundTask?.cancel()
        backgroundTask = nil
    }

    private func startBackground(after index: Int) {
        guard !cancelled, backgroundTask == nil else { return }
        backgroundTask = Task {
            // 从当前位置往后，再回头补前面的。
            let order = Array(groups.indices.filter { $0 > index }) + Array(groups.indices.filter { $0 <= index })
            var i = 0
            while i < order.count, !Task.isCancelled, !cancelled {
                await translate(Array(order[i..<min(i + 40, order.count)]))
                i += 40
            }
        }
    }

    private func translate(_ indices: [Int]) async {
        guard !cancelled, !Task.isCancelled else { return }
        let todo = indices.filter { translated[$0] == nil }.map { ($0, groups[$0].text) }
        guard !todo.isEmpty else { return }
        let pairs: [(Int, String)]
        if let translator {
            pairs = await translator(todo)
        } else {
            pairs = await Self.run(todo, from: source, to: target)
        }
        guard !cancelled, !Task.isCancelled else { return }
        for (i, text) in pairs { translated[i] = text }
    }

    /// 翻译一批文字（每批新建会话：TranslationSession 不能跨隔离域传递）。
    private nonisolated static func run(_ items: [(Int, String)], from: Locale.Language, to: Locale.Language) async
        -> [(Int, String)]
    {
        guard #available(macOS 26, *) else { return [] }
        let session = TranslationSession(installedSource: from, target: to)
        let requests = items.map { TranslationSession.Request(sourceText: $0.1, clientIdentifier: String($0.0)) }
        guard let responses = try? await session.translations(from: requests) else { return [] }
        return responses.compactMap { r in r.clientIdentifier.flatMap(Int.init).map { ($0, r.targetText) } }
    }
}
