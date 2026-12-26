import AppKit
import SwiftUI

/// 创作者主页统计项（粉丝、关注、获赞、投稿、订阅者、视频数等）。
struct CreatorProfileStat: Identifiable, Hashable {
    let id: String
    let value: String
    let label: String

    init(id: String? = nil, value: String, label: String = "") {
        self.id = id ?? (label.isEmpty ? value : label)
        self.value = value
        self.label = label
    }
}

/// 双平台创作者个人主页统一顶部英雄横幅与身份头卡（B 站 UP 主空间与 YouTube 频道页共用）。
///
/// 布局结构：
/// - 顶部圆角英雄横幅（有真实头图时展示头图，缺省/加载时呈现基于头像取色与平台强调色的 `FluidAmbientBackground`），
///   顶部悬浮 `onMedia` 镜面液态玻璃返回按钮与快捷操作组（平台标识、复制链接、浏览器打开）；
/// - 头像与横幅底边优雅交叠，带背景挖空描边环与微弱平台色光晕；
/// - 创作者名称、等级/Handle、官方认证、可展开多行简介与等宽数字统计胶囊；
/// - 右侧原生液态玻璃关注 / 订阅主按钮，浅色 / 深色 / 暗夜模式均保持高对比与通透层次。
struct CreatorProfileHeader: View {
    let accent: Color
    let platformLabel: String
    let bannerURL: URL?
    let avatarURL: URL?
    let name: String
    var isNameEmphasized = false
    var handle = ""
    var level: Int?
    var official = ""
    var bio = ""
    var stats: [CreatorProfileStat] = []
    let isFollowing: Bool
    let followTitle: String
    var followDisabled = false
    var followHelp = ""
    var profileURL: URL?
    let onClose: () -> Void
    let onToggleFollow: () -> Void
    var onCopyLink: (() -> Void)?

    @State private var bioExpanded = false
    @State private var followHovered = false
    @State private var backHovered = false
    @State private var copyHovered = false
    @State private var browserHovered = false

    private var canExpandBio: Bool {
        bio.count > 72 || bio.contains("\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if bannerURL == nil && stats.isEmpty && bio.isEmpty && official.isEmpty && level == nil {
                compactProfile
            } else {
                heroBanner
                identityRow
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.mPlus)
    }

    /// Public channel feeds have a name but no artwork. Leave room for another row of videos.
    private var compactProfile: some View {
        HStack(spacing: TwinSpacing.l) {
            TwinBackButton(action: onClose)
            portrait(size: 58)
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                Text(platformLabel)
                    .font(TwinFont.label)
                    .foregroundStyle(TwinTheme.text(for: accent))
                titleRow
            }
            Spacer(minLength: TwinSpacing.s)
            if let profileURL {
                if let onCopyLink {
                    Button(action: onCopyLink) { Image(systemName: "link") }
                        .buttonStyle(.borderless).twinIconLabel("复制主页链接")
                }
                Link(destination: profileURL) { Image(systemName: "safari") }
                    .buttonStyle(.borderless).twinIconLabel("在浏览器中打开")
            }
            followButton
        }
        .font(TwinFont.videoTitle)
        .padding(.vertical, TwinSpacing.m)
        .padding(.horizontal, TwinSpacing.l)
        .background {
            RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
                .fill(LinearGradient(colors: [accent.opacity(0.09), TwinTheme.fill, .clear],
                                     startPoint: .leading, endPoint: .trailing))
        }
    }

    private func portrait(size: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: [accent.opacity(0.18), accent.opacity(0.04)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            let initials = name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1).uppercased()
            if !initials.isEmpty {
                Text(initials)
                    .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                    .foregroundStyle(TwinTheme.text(for: accent))
                    .lineLimit(1).minimumScaleFactor(0.6)
            } else {
                Image(systemName: "person.fill").foregroundStyle(.secondary)
            }
            RemoteImage(url: avatarURL, contentMode: .fill, width: 180)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    // MARK: - Hero Banner

    private var heroBanner: some View {
        ZStack {
            // 氛围流体底图：即使频道未设置横幅或横幅加载中，也能呈现与头像/平台呼应的高级色彩层次。
            FluidAmbientBackground(coverURL: avatarURL, accent: accent, isPlaying: false)

            if let bannerURL {
                RemoteImage(url: bannerURL, contentMode: .fill, width: 1200)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            // 顶部微压暗，确保任何亮色横幅上方的悬浮玻璃控件都清晰可读。
            LinearGradient(
                colors: [Color.black.opacity(0.32), .clear],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.48)
            )
            .allowsHitTesting(false)

            // 底部柔和压暗与微弱平台色氛围收口，承接交叠头像与主体内容。
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.16), Color.black.opacity(0.46)],
                startPoint: UnitPoint(x: 0.5, y: 0.40),
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            // 顶部悬浮液态玻璃控制栏
            VStack {
                HStack(alignment: .center, spacing: TwinSpacing.s) {
                    bannerIconButton(
                        systemImage: "chevron.left",
                        help: "返回（Esc）",
                        hovered: $backHovered,
                        action: onClose
                    )

                    Spacer()

                    HStack(spacing: TwinSpacing.s) {
                        platformBadge

                        if profileURL != nil {
                            if let onCopyLink {
                                bannerIconButton(
                                    systemImage: "link",
                                    help: "复制主页链接",
                                    hovered: $copyHovered,
                                    action: onCopyLink
                                )
                            }
                            bannerIconButton(
                                systemImage: "safari",
                                help: "在浏览器中打开",
                                hovered: $browserHovered
                            ) {
                                if let profileURL { NSWorkspace.shared.open(profileURL) }
                            }
                        }
                    }
                }
                .padding(TwinSpacing.m)

                Spacer()
            }
        }
        .frame(height: 148)
        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.34), TwinTheme.hairline],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .twinShadow(.card)
    }

    private var platformBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 7, height: 7)
            Text(platformLabel)
                .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }
        .padding(.horizontal, TwinSpacing.sPlus)
        .frame(height: 30)
        .twinSpecularGlass(in: Capsule(), accent: accent, onMedia: true)
    }

    private func bannerIconButton(
        systemImage: String,
        help: String,
        hovered: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: TwinFont.Size.body, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.twinPress)
        .twinSpecularGlass(in: Circle(), hovered: hovered.wrappedValue, interactive: true, onMedia: true)
        .onHover { hovered.wrappedValue = $0 }
        .twinIconLabel(help)
    }

    // MARK: - Overlapping Avatar & Identity Row

    private var identityRow: some View {
        HStack(alignment: .top, spacing: TwinSpacing.l) {
            avatarView
                .offset(y: -36)
                .padding(.bottom, -36)

            VStack(alignment: .leading, spacing: 6) {
                titleRow

                if !official.isEmpty {
                    Label(official, systemImage: "checkmark.seal.fill")
                        .font(TwinFont.small)
                        .foregroundStyle(TwinTheme.fontYellow1)
                        .lineLimit(1)
                }

                if !bio.isEmpty {
                    bioSection
                }

                if !stats.isEmpty {
                    statsRow
                        .padding(.top, 2)
                }
            }
            .padding(.top, TwinSpacing.m)

            Spacer(minLength: TwinSpacing.m)

            followButton
                .padding(.top, TwinSpacing.m)
        }
        .padding(.horizontal, TwinSpacing.l)
    }

    private var avatarView: some View {
        ZStack {
            Circle()
                .fill(TwinTheme.background)
                .frame(width: 92, height: 92)

            portrait(size: 84)
                .overlay {
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [accent.opacity(0.55), TwinTheme.hairline],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.2
                        )
                }
        }
        .twinShadow(.floating)
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: TwinSpacing.s) {
            Text(name.isEmpty ? " " : name)
                .font(TwinFont.pageTitle)
                .foregroundStyle(isNameEmphasized ? TwinTheme.text(for: accent) : .primary)
                .lineLimit(1)

            if let level, level > 0 {
                Text("LV\(level)")
                    .font(.system(size: TwinFont.Size.tiny, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        TwinTheme.fontYellow1,
                        in: RoundedRectangle(cornerRadius: TwinRadius.badge, style: .continuous)
                    )
            }

            if !handle.isEmpty {
                Text(handle)
                    .font(TwinFont.meta)
                    .foregroundStyle(TwinTheme.fontGrey)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var bioSection: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Text(bio)
                .font(TwinFont.small)
                .foregroundStyle(TwinTheme.textSoft)
                .lineLimit(bioExpanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if canExpandBio {
                Button {
                    withAnimation(TwinMotion.quick) { bioExpanded.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text(bioExpanded ? "收起简介" : "展开简介")
                        Image(systemName: bioExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: TwinFont.Size.micro, weight: .bold))
                    }
                    .font(.system(size: TwinFont.Size.caption, weight: .medium))
                    .foregroundStyle(TwinTheme.text(for: accent))
                }
                .buttonStyle(.twinPress)
            }
        }
    }

    private var statsRow: some View {
        HStack(spacing: TwinSpacing.s) {
            ForEach(stats) { stat in
                HStack(spacing: TwinSpacing.xs) {
                    Text(stat.value)
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                    if !stat.label.isEmpty {
                        Text(stat.label)
                            .font(TwinFont.caption)
                            .foregroundStyle(TwinTheme.fontGrey)
                    }
                }
                .padding(.horizontal, TwinSpacing.sPlus)
                .padding(.vertical, 5)
                .twinCapsule(.neutral)
                .overlay {
                    Capsule()
                        .strokeBorder(TwinTheme.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var followButton: some View {
        Button(action: onToggleFollow) {
            HStack(spacing: 6) {
                Image(systemName: isFollowing ? "checkmark" : "plus")
                    .font(.system(size: TwinFont.Size.caption, weight: .bold))
                Text(followTitle)
                    .font(.system(size: TwinFont.Size.body, weight: .semibold))
            }
            .foregroundStyle(isFollowing ? TwinTheme.fontGrey : TwinTheme.text(for: accent))
            .padding(.horizontal, 18)
            .frame(height: 34)
            .twinSpecularGlass(
                in: Capsule(),
                accent: isFollowing ? nil : accent,
                hovered: followHovered,
                interactive: true,
                onMedia: false
            )
            .overlay {
                if !isFollowing {
                    Capsule()
                        .strokeBorder(accent.opacity(0.42), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.twinPress)
        .onHover { followHovered = $0 }
        .disabled(followDisabled)
        .help(followHelp)
    }
}
