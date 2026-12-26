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
    /// - `onMedia == true` 时在 macOS 26+ 使用 `.glassEffect(.clear)`（玻璃层固定 `.light` 外观，避免 `.dark` 外观把 `.clear` 玻璃压成实心黑底），
    ///   不叠加实色黑底遮挡折射，同时在浅色/深色模式与纯白视频帧上都保持通透折射与白色图标高对比可读；
    /// - `onMedia == false` 时自适应系统浅色/深色外观（用于侧栏、命令面板等常规界面浮层）；
    /// - macOS 15 使用 `.ultraThinMaterial` + 镜面受光渐变 + 细高光描边。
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
        if reduceTransparency {
            // Keep the control glyphs legible when macOS replaces clear glass with a solid fill.
            let surface = content
                .background(TwinTheme.grey1, in: shape)
                .overlay(shape.strokeBorder(TwinTheme.hairline, lineWidth: 1).allowsHitTesting(false))
            if onMedia { surface.environment(\.colorScheme, .dark) } else { surface }
        } else if hdr.active {
            // HDR 安全路径：禁止背景采样模糊，仅用半透遮罩与镜面高光描边维持质感。
            let hdrSurface = content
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
            if onMedia {
                hdrSurface.environment(\.colorScheme, .dark)
            } else {
                hdrSurface
            }
        } else if #available(macOS 26, *) {
            // `onMedia` 覆盖在视频/封面之上，使用 macOS 26 专为媒体浮层设计的 `.clear` 液态玻璃。
            // 注意：macOS 26/27 下 `.glassEffect(.clear)` 在 `.colorScheme == .dark` 中会被系统压成近乎实心的纯黑，
            // 因此仅对玻璃背景层固定 `.environment(\.colorScheme, .light)`，既让视频色彩通透折射（浅色/深色模式一致），
            // 又不会把外层控件内的弹出菜单/设置面板强制改成浅色。
            let baseStyle: Glass = onMedia ? .clear : .regular
            let baseGlass: Glass = interactive ? baseStyle.interactive() : baseStyle
            let tintedGlass: Glass = {
                if let accent {
                    return baseGlass.tint(accent.opacity(hovered ? 0.16 : 0.10))
                }
                return baseGlass
            }()
            if onMedia {
                content
                    .background {
                        Color.clear
                            .glassEffect(tintedGlass, in: shape)
                            .environment(\.colorScheme, .light)
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        if hovered || accent != nil {
                            shape
                                .strokeBorder(specularStroke, lineWidth: hovered ? 0.65 : 0.5)
                                .opacity(hovered ? 0.55 : 0.35)
                                .allowsHitTesting(false)
                        }
                    }
                    .animation(TwinMotion.hover, value: hovered)
            } else {
                content
                    .glassEffect(tintedGlass, in: shape)
                    .overlay {
                        if hovered || accent != nil {
                            shape
                                .strokeBorder(specularStroke, lineWidth: hovered ? 0.65 : 0.5)
                                .opacity(hovered ? 0.55 : 0.35)
                                .allowsHitTesting(false)
                        }
                    }
                    .animation(TwinMotion.hover, value: hovered)
            }
        } else {
            let fallback = content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if onMedia {
                            shape.fill(Color.black.opacity(hovered ? 0.24 : 0.18))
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
            if onMedia {
                fallback.environment(\.colorScheme, .dark)
            } else {
                fallback
            }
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
