import AppKit
import SwiftUI

/// 原生 AppKit 毛玻璃材质桥接（参考 IINA / CodeEdit / Ice 的 `NSVisualEffectView` 用法）。
struct TwinVibrancyView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var emphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.isEmphasized = emphasized
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.isEmphasized != emphasized { nsView.isEmphasized = emphasized }
        if nsView.state != .followsWindowActiveState { nsView.state = .followsWindowActiveState }
    }
}

extension View {
    /// 为视图铺设原生 `NSVisualEffectView` 材质背景。
    func twinVibrancy(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) -> some View {
        background {
            TwinVibrancyView(material: material, blendingMode: blendingMode)
                .allowsHitTesting(false)
        }
    }

    /// 液态玻璃与镜面高光描边底板：
    /// - 播放 HDR 时（`PlayerHDRState.shared.active == true`）自动退回不采样背景的深色半透遮罩，避免高光被截断为 SDR；
    /// - `onMedia == true` 时强制深色磨砂液态玻璃（深色半透底衬 + `.environment(\.colorScheme, .dark)`），保证浅色模式与纯白视频帧上白色图标/文字依然高对比清晰可读；
    /// - `onMedia == false` 时自适应系统浅色/深色外观（用于侧栏、命令面板等常规界面浮层）；
    /// - macOS 26+ 在非 HDR 时使用系统 `.glassEffect` 并叠加镜面高光描边；
    /// - macOS 15 使用 `.ultraThinMaterial` + 左上到右下镜面受光渐变 + 强调色边缘微光 + 悬停抬升光泽。
    func twinSpecularGlass<S: InsettableShape>(
        in shape: S,
        accent: Color? = nil,
        hovered: Bool = false,
        interactive: Bool = false,
        onMedia: Bool = false
    ) -> some View {
        modifier(
            TwinSpecularGlassModifier(
                shape: shape,
                accent: accent,
                hovered: hovered,
                interactive: interactive,
                onMedia: onMedia))
    }

    /// 浮动控制条与侧栏胶囊的悬停微交互：柔和胶囊底色（经 `.twinCapsule`）、微弱缩放与高光描边。
    func twinHoverPill(accent: Color? = nil, active: Bool = false, onMedia: Bool = false) -> some View {
        modifier(TwinHoverPillModifier(accent: accent, active: active, onMedia: onMedia))
    }
}

// MARK: - Specular Liquid Glass Modifier

private struct TwinSpecularGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let accent: Color?
    let hovered: Bool
    let interactive: Bool
    let onMedia: Bool

    @State private var hdr = PlayerHDRState.shared

    private var specularSheen: LinearGradient {
        let topOpacity = onMedia ? (hovered ? 0.16 : 0.10) : (hovered ? 0.24 : 0.15)
        let midOpacity = onMedia ? (hovered ? 0.04 : 0.02) : (hovered ? 0.06 : 0.03)
        return LinearGradient(
            colors: [
                Color.white.opacity(topOpacity),
                Color.white.opacity(midOpacity),
                Color.clear,
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var specularStroke: LinearGradient {
        let midColor = accent?.opacity(hovered ? 0.36 : 0.22) ?? Color.white.opacity(hovered ? 0.20 : 0.12)
        let trailingColor = accent?.opacity(hovered ? 0.18 : 0.10) ?? Color.white.opacity(0.08)
        return LinearGradient(
            colors: [
                Color.white.opacity(hovered ? 0.52 : 0.38),
                midColor,
                trailingColor,
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if onMedia {
            surface(content)
                .environment(\.colorScheme, .dark)
        } else {
            surface(content)
        }
    }

    @ViewBuilder
    private func surface(_ content: Content) -> some View {
        if hdr.active {
            // HDR 安全路径：禁止背景采样模糊，仅用半透遮罩与镜面高光描边维持质感。
            content
                .background {
                    ZStack {
                        shape.fill(TwinTheme.scrim)
                        if let accent {
                            shape.fill(accent.opacity(hovered ? 0.14 : 0.08))
                        }
                        shape.fill(specularSheen)
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    shape
                        .strokeBorder(specularStroke, lineWidth: hovered ? 0.9 : 0.75)
                        .allowsHitTesting(false)
                }
                .animation(TwinMotion.hover, value: hovered)
        } else if #available(macOS 26, *) {
            let baseGlass: Glass = interactive ? .regular.interactive() : .regular
            let tintedGlass: Glass = {
                if onMedia {
                    return baseGlass.tint(Color.black.opacity(hovered ? 0.50 : 0.44))
                }
                return accent.map { baseGlass.tint($0.opacity(hovered ? 0.16 : 0.10)) } ?? baseGlass
            }()
            content
                .background {
                    if onMedia {
                        ZStack {
                            shape.fill(Color.black.opacity(hovered ? 0.32 : 0.26))
                            if let accent {
                                shape.fill(accent.opacity(hovered ? 0.14 : 0.08))
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .glassEffect(tintedGlass, in: shape)
                .overlay {
                    shape
                        .fill(specularSheen)
                        .opacity(hovered ? 0.75 : 0.40)
                        .allowsHitTesting(false)
                }
                .overlay {
                    shape
                        .strokeBorder(specularStroke, lineWidth: hovered ? 0.85 : 0.65)
                        .allowsHitTesting(false)
                }
                .animation(TwinMotion.hover, value: hovered)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if onMedia {
                            shape.fill(Color.black.opacity(hovered ? 0.52 : 0.46))
                        }
                        if let accent {
                            shape.fill(accent.opacity(hovered ? 0.14 : 0.08))
                        }
                        shape.fill(specularSheen)
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    shape
                        .strokeBorder(specularStroke, lineWidth: hovered ? 0.9 : 0.75)
                        .allowsHitTesting(false)
                }
                .twinShadow(hovered ? .card : .raised)
                .animation(TwinMotion.hover, value: hovered)
        }
    }
}

// MARK: - Hover Pill Modifier

private struct TwinHoverPillModifier: ViewModifier {
    let accent: Color?
    let active: Bool
    let onMedia: Bool

    @State private var isHovered = false

    private var capsuleStyle: TwinCapsuleStyle {
        if active {
            if onMedia {
                return accent.map { .onMediaAccent($0) } ?? .onMedia
            }
            return accent.map { .tinted($0) } ?? .neutral
        }
        return isHovered ? (onMedia ? .onMedia : .neutral) : .clear
    }

    func body(content: Content) -> some View {
        content
            .twinCapsule(capsuleStyle)
            .overlay {
                if active || isHovered {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    (active ? (accent ?? Color.white) : Color.white).opacity(active ? 0.44 : 0.24),
                                    (active ? (accent ?? Color.white) : Color.white).opacity(active ? 0.14 : 0.06),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.65
                        )
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(isHovered && !TwinMotion.reduced ? 1.03 : 1.0)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .animation(TwinMotion.hover, value: isHovered)
            .animation(TwinMotion.quick, value: active)
    }
}
