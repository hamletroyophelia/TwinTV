import SwiftUI

/// 评论 / 弹幕共用的输入框：文本框 + 发送按钮。
/// - 未登录时禁用并提示；发送中显示进度并禁用，防止连点重复发送；
/// - 获得焦点时通知菜单栏“正在输入”，不带修饰键的快捷键（空格、D、方向键……）暂时让位；
/// - 回车发送（多行输入时 ⌘回车 发送、回车换行）。
struct TwinComposer: View {
    @Binding var text: String
    var placeholder = ""
    var sending = false
    /// 最多显示几行；1 为单行（回车直接发送）。
    var lineLimit = 1
    var sendTitle = "发送"
    let onSend: () -> Void
    @FocusState private var focused: Bool
    @State private var account = AccountModel.shared

    private var canSend: Bool {
        account.isLoggedIn && !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: TwinSpacing.s) {
            TextField(
                account.isLoggedIn ? placeholder : "登录后才能发送（在“我的”页面扫码登录）", text: $text,
                axis: lineLimit > 1 ? .vertical : .horizontal
            )
            .textFieldStyle(.plain)
            .font(TwinFont.body)
            .lineLimit(1...max(1, lineLimit))
            .focused($focused)
            .disabled(!account.isLoggedIn || sending)
            .onSubmit { if lineLimit == 1, canSend { onSend() } }
            .padding(.horizontal, TwinSpacing.sPlus)
            .padding(.vertical, 6)
            .frame(minHeight: 30)
            .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous)
                    .strokeBorder(TwinTheme.hairline, lineWidth: 0.5)
            )
            Button(action: onSend) {
                Group {
                    if sending { ProgressView().controlSize(.small) } else { Text(sendTitle).font(.system(size: TwinFont.Size.small, weight: .semibold)) }
                }
                .foregroundStyle(canSend || sending ? .white : TwinTheme.fontGrey)
                .frame(width: 54, height: 30)
                .background(
                    canSend || sending ? TwinTheme.bilibili : TwinTheme.fillStrong,
                    in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.twinPress)
            .disabled(!canSend)
            .animation(TwinMotion.quick, value: canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .help(lineLimit > 1 ? "发送（⌘回车）" : "发送（回车）")
        }
        .onChange(of: focused) { _, now in PlaybackMenuState.shared.typing = now }
        .onDisappear { if focused { PlaybackMenuState.shared.typing = false } }
        // Esc：先退出输入（不关播放页）。
        .onExitCommand { focused = false }
    }
}
