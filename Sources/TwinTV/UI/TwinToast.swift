import SwiftUI

/// 一条提示。
struct TwinToastMessage: Equatable, Identifiable {
    enum Kind {
        /// 普通说明。
        case info
        /// 操作成功。
        case success
        /// 操作失败 / 被拒绝。
        case error
    }

    let id = UUID()
    var text: String
    var kind: Kind = .info

    /// 停留时间（秒）：错误信息要读完原因，留得久一些。
    var duration: Double { kind == .error ? 4 : 2 }

    var systemImage: String? {
        switch kind {
        case .info: nil
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.circle.fill"
        }
    }
}

/// 一个页面的提示条状态：显示、定时消失。所有页面的提示都走它（配合 `.twinToast(_:)`），
/// 不再各自写“赋值 + sleep + 清空”。同一时间只显示一条，新的替换旧的；旧提示的计时到期不会清掉新提示。
@MainActor
@Observable
final class TwinToastState {
    private(set) var current: TwinToastMessage?
    @ObservationIgnored private let durationScale: Double
    @ObservationIgnored private var dismissal: Task<Void, Never>?

    /// - Parameter durationScale: 停留时间的倍数，测试里用很小的值。
    init(durationScale: Double = 1) {
        self.durationScale = durationScale
    }

    func show(_ text: String, kind: TwinToastMessage.Kind = .info) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let message = TwinToastMessage(text: text, kind: kind)
        dismissal?.cancel()
        withAnimation(TwinMotion.standard) { current = message }
        let seconds = message.duration * durationScale
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.current?.id == message.id else { return }
            withAnimation(TwinMotion.standard) { self.current = nil }
        }
    }

    /// 显示一个错误（取 B 站返回的原因）。
    func show(error: Error) {
        show((error as? BiliError)?.message ?? error.localizedDescription, kind: .error)
    }

    func dismiss() {
        dismissal?.cancel()
        withAnimation(TwinMotion.standard) { current = nil }
    }
}

/// 底部玻璃提示条。成功 / 错误带图标与颜色。
struct TwinToast: View {
    let message: TwinToastMessage

    init(_ message: TwinToastMessage) {
        self.message = message
    }

    private var tint: Color {
        switch message.kind {
        case .info: .primary
        case .success: TwinTheme.success
        case .error: TwinTheme.error
        }
    }

    /// 短提示是胶囊；长到要换行时改成圆角矩形（胶囊两端太圆，多行文字的角会顶出去）。
    private var wraps: Bool { message.text.count > 28 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: wraps ? TwinRadius.card + 4 : 100, style: .continuous)
        return HStack(alignment: .firstTextBaseline, spacing: TwinSpacing.s) {
            if let icon = message.systemImage {
                Image(systemName: icon).font(.system(size: TwinFont.Size.lead, weight: .semibold)).foregroundStyle(tint)
            }
            Text(message.text).font(TwinFont.body).multilineTextAlignment(.leading).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, wraps ? 11 : 9)
        .frame(maxWidth: 520)
        .twinGlass(in: shape)
        .twinShadow(.raised)
        .accessibilityElement(children: .combine)
        .accessibilityLabel((message.kind == .error ? "错误：" : "") + message.text)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// 读提示状态的地方收在这个修饰器里：提示出现 / 消失只重算这一层，不重算挂它的整个页面。
private struct TwinToastModifier: ViewModifier {
    let state: TwinToastState

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message = state.current {
                TwinToast(message).padding(.bottom, 28).id(message.id)
            }
        }
    }
}

extension View {
    /// 在这个视图底部显示 `state` 的提示条。
    func twinToast(_ state: TwinToastState) -> some View { modifier(TwinToastModifier(state: state)) }
}
