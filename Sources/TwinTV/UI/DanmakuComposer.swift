import SwiftUI

/// 播放器下方的弹幕输入条（和 B 站网页的位置一样）：左边是弹幕开关，中间输入，回车发送。
/// 点播发在当前播放位置；直播发到房间里，马上出现在画面上。都是普通白色滚动弹幕。
struct DanmakuComposer: View {
    @Binding var danmakuOn: Bool
    var sending: Bool
    var placeholder = "发个友善的弹幕见证当下"
    let send: (String) async -> String?
    @State private var draft = ""
    @State private var notice: (text: String, isError: Bool)?

    var body: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            Button { danmakuOn.toggle() } label: {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: danmakuOn ? "text.bubble.fill" : "text.bubble")
                        .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                    Text("弹幕")
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                }
                .foregroundStyle(danmakuOn ? TwinTheme.bilibiliText : TwinTheme.fontGrey)
                .padding(.horizontal, TwinSpacing.sPlus)
                .frame(height: 30)
                .twinCapsule(danmakuOn ? .tinted(TwinTheme.bilibili) : .neutral)
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .animation(TwinMotion.quick, value: danmakuOn)
            .help(danmakuOn ? "关闭弹幕（D）" : "显示弹幕（D）")
            TwinComposer(text: $draft, placeholder: placeholder, sending: sending) {
                let text = draft
                Task {
                    if let error = await send(text) {
                        show(error, isError: true)
                    } else {
                        draft = ""
                        show("弹幕已发送", isError: false)
                    }
                }
            }
            if let notice {
                Text(notice.text).font(TwinFont.meta).foregroundStyle(notice.isError ? TwinTheme.error : TwinTheme.fontGrey)
                    .lineLimit(1).transition(.opacity)
            }
        }
        .padding(.horizontal, TwinSpacing.sPlus)
        .padding(.vertical, TwinSpacing.s)
        .twinFrostedGlass(in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
    }

    private func show(_ text: String, isError: Bool) {
        withAnimation(TwinMotion.standard) { notice = (text, isError) }
        Task {
            try? await Task.sleep(for: .seconds(isError ? 5 : 2))
            withAnimation(TwinMotion.standard) { if notice?.text == text { notice = nil } }
        }
    }
}
