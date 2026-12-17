import SwiftUI
import Translation

/// 设置里的“翻译语言包”：列出常见字幕语言 → 系统首选语言的离线翻译包状态，未安装的可直接下载
/// （系统弹出的下载确认框，由 `.translationTask` + `prepareTranslation()` 触发）。
struct TranslationPacksSection: View {
    static let sources: [(code: String, name: String)] = [
        ("en", "英语"), ("ja", "日语"), ("ko", "韩语"), ("fr", "法语"), ("de", "德语"), ("es", "西班牙语"), ("ru", "俄语"),
    ]

    @State private var status: [String: LanguageAvailability.Status] = [:]
    @State private var config: TranslationSession.Configuration?
    @State private var downloading: String?

    var body: some View {
        ForEach(Self.sources, id: \.code) { source in
            HStack {
                Text("\(source.name) → \(targetName)")
                Spacer()
                switch status[source.code] {
                case .installed:
                    Label("已下载", systemImage: "checkmark.circle.fill").foregroundStyle(TwinTheme.success).labelStyle(.titleAndIcon)
                        .font(.caption)
                case .supported:
                    if downloading == source.code {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("下载") { download(source.code) }
                    }
                case .unsupported:
                    Text("不支持").font(.caption).foregroundStyle(.secondary)
                default:
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task { await refresh() }
        .translationTask(config) { session in
            // 系统弹出下载确认；装好或取消后刷新状态。
            // 会话只在这个闭包里用一次，不会被并发访问。
            nonisolated(unsafe) let s = session
            try? await s.prepareTranslation()
            downloading = nil
            await refresh()
        }
    }

    private var targetName: String {
        let target = SubtitleTranslator.targetLanguage
        return Locale.current.localizedString(forLanguageCode: target.languageCode?.identifier ?? "") ?? "中文"
    }

    private func download(_ code: String) {
        downloading = code
        let new = TranslationSession.Configuration(
            source: Locale.Language(identifier: code), target: SubtitleTranslator.targetLanguage)
        if config?.source == new.source, config?.target == new.target {
            config?.invalidate()
        } else {
            config = new
        }
    }

    private func refresh() async {
        let availability = LanguageAvailability()
        for source in Self.sources {
            status[source.code] = await availability.status(
                from: Locale.Language(identifier: source.code), to: SubtitleTranslator.targetLanguage)
        }
    }
}
