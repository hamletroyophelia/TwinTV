import SwiftUI

/// 播放页内嵌的时间点书签区（B 站与 YouTube 共用）：
/// 一键记录当前时间点（也支持 ⌘B），点击任意书签立即跳转，支持添加备注与删除。
struct VideoBookmarksSection: View {
    let videoKey: String
    let videoTitle: String
    var accent: Color = TwinTheme.bilibili
    let currentTime: () -> Double
    let onSeek: (Double) -> Void
    var onNotice: ((String) -> Void)? = nil

    @State private var store = BookmarkStore.shared
    @State private var draftNote = ""
    @State private var adding = false

    private var items: [VideoBookmark] { store.bookmarks(for: videoKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.s) {
            HStack(spacing: TwinSpacing.s) {
                Label("时间点书签", systemImage: "bookmark")
                    .font(.system(size: TwinFont.Size.small, weight: .semibold))
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(TwinFont.caption)
                        .foregroundStyle(TwinTheme.fontGrey)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(TwinMotion.quick) { adding.toggle() }
                } label: {
                    Label(adding ? "收起" : "记一笔（⌘B）", systemImage: adding ? "chevron.up" : "plus")
                        .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                        .foregroundStyle(TwinTheme.text(for: accent))
                        .padding(.horizontal, TwinSpacing.s)
                        .frame(height: 22)
                        .twinCapsule(.tinted(accent))
                }
                .buttonStyle(.twinPress)
            }

            if adding {
                HStack(spacing: TwinSpacing.s) {
                    TextField("备注（可选，回车记录当前时间点）", text: $draftNote)
                        .textFieldStyle(.plain)
                        .font(TwinFont.small)
                        .padding(.horizontal, TwinSpacing.sPlus)
                        .frame(height: 28)
                        .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous)
                                .strokeBorder(TwinTheme.hairline, lineWidth: 0.5)
                        )
                        .onSubmit { addNow() }
                    Button("记录") { addNow() }
                        .buttonStyle(.twinPress)
                        .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                        .foregroundStyle(TwinTheme.text(for: accent))
                        .padding(.horizontal, TwinSpacing.sPlus)
                        .frame(height: 28)
                        .twinCapsule(.tinted(accent))
                }
            }

            if !items.isEmpty {
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    ForEach(items) { bm in
                        HStack(spacing: TwinSpacing.s) {
                            Button {
                                onSeek(bm.timeSeconds)
                            } label: {
                                HStack(spacing: TwinSpacing.s) {
                                    Text(TwinFormat.sec2Time(Int(bm.timeSeconds)))
                                        .font(.system(size: TwinFont.Size.small, weight: .medium, design: .monospaced))
                                        .foregroundStyle(TwinTheme.text(for: accent))
                                    Text(bm.note.isEmpty ? "时间点书签" : bm.note)
                                        .font(.system(size: TwinFont.Size.small))
                                        .foregroundStyle(TwinTheme.textSoft)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.twinPress)
                            Button {
                                withAnimation(TwinMotion.quick) { store.remove(id: bm.id) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                                    .foregroundStyle(TwinTheme.fontGrey)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.twinIcon)
                            .help("删除书签")
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
        .onReceive(NotificationCenter.default.publisher(for: .twinAddBookmark)) { _ in
            addNow()
        }
    }

    private func addNow() {
        let t = currentTime()
        let bm = store.add(videoKey: videoKey, title: videoTitle, timeSeconds: t, note: draftNote)
        draftNote = ""
        adding = false
        onNotice?("已记录书签 \(TwinFormat.sec2Time(Int(bm.timeSeconds)))")
    }
}
