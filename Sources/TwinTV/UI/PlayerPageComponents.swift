import SwiftUI

/// 播放页（B 站视频、直播、YouTube）共用的小组件：同一套字号、颜色、圆角、阴影。
/// 强调色按平台传入（B 站粉 / YouTube 红），其余一律中性灰。

/// 作者行：头像（可带角标）、名字、粉丝 / 订阅数、关注按钮。
struct CreatorRow: View {
    let avatar: URL?
    let name: String
    let subtitle: String
    var badge: String?
    var accent: Color = TwinTheme.bilibili
    /// nil 时不显示关注按钮。
    var following: Bool?
    var followLabel = "+ 关注"
    var followingLabel = "已关注"
    var onOpen: (() -> Void)?
    var onToggleFollow: (() -> Void)?

    var body: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            Button { onOpen?() } label: {
                RemoteImage(url: avatar, width: 72)
                    .background(TwinTheme.placeholder)
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(TwinTheme.hairline))
                    .overlay(alignment: .bottomTrailing) {
                        if let badge {
                            Text(badge)
                                .font(.system(size: TwinFont.Size.nano, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 3).padding(.vertical, 1)
                                .twinCapsule(.filled(accent))
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.twinPress)
            .allowsHitTesting(onOpen != nil)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: TwinSpacing.s) {
                    Button { onOpen?() } label: {
                        Text(name).font(TwinFont.sectionTitle).lineLimit(1)
                    }
                    .buttonStyle(.twinPress)
                    .allowsHitTesting(onOpen != nil)
                    if let following {
                        Button(following ? followingLabel : followLabel) { onToggleFollow?() }
                            .buttonStyle(.twinPress)
                            .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                            .foregroundStyle(following ? TwinTheme.fontGrey : TwinTheme.text(for: accent))
                            .padding(.horizontal, 9).frame(height: 22)
                            .twinCapsule(following ? .neutral : .tinted(accent))
                            .overlay {
                                if !following {
                                    Capsule().strokeBorder(accent.opacity(0.35), lineWidth: 0.75)
                                }
                            }
                    }
                }
                if !subtitle.isEmpty {
                    Text(subtitle).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                }
            }
        }
    }
}

/// 点赞 / 投币 / 收藏 / 分享等操作：圆形图标按钮 + 下方数字。激活时填强调色。
struct PlayerActionButton: View {
    let icon: String
    var fallback = "circle"
    let label: String
    var active = false
    var accent: Color = TwinTheme.bilibili
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: TwinSpacing.xs) {
                OpenIcon(name: icon, size: 17, fallback: fallback)
                    .foregroundStyle(active ? TwinTheme.text(for: accent) : (hovering ? TwinTheme.text(for: accent) : TwinTheme.textSoft))
                    .frame(width: 40, height: 40)
                    .twinFrostedGlass(in: Circle(), tint: active ? accent.opacity(0.16) : nil)
                    .overlay {
                        if active {
                            Circle().strokeBorder(accent.opacity(0.45), lineWidth: 0.75)
                        }
                    }
                Text(label)
                    .font(TwinFont.stat)
                    .foregroundStyle(active ? TwinTheme.text(for: accent) : TwinTheme.fontGrey)
                    .lineLimit(1)
            }
            .frame(minWidth: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.twinPress)
        .onHover { hovering = $0 }
        .animation(TwinMotion.hover, value: hovering)
        .animation(TwinMotion.quick, value: active)
    }
}

/// 标题下的一行元信息（播放量、弹幕数、日期等）：Lucide 图标 + 灰色小字，放不下时换行。
struct PlayerMetaRow: View {
    struct Item: Hashable {
        var icon: String?
        var text: String
    }
    let items: [Item]

    var body: some View {
        FlowLayout(spacing: TwinSpacing.mPlus) {
            ForEach(items.filter { !$0.text.isEmpty }, id: \.self) { item in
                HStack(spacing: TwinSpacing.xs) {
                    if let icon = item.icon { OpenIcon(name: icon, size: 12, fallback: "circle") }
                    Text(item.text).textSelection(.enabled)
                }
            }
        }
        .font(TwinFont.meta)
        .foregroundStyle(TwinTheme.fontGrey)
    }
}

/// 简介 / 信息卡片的统一玻璃底板（与播放页右侧面板使用同一套隔离玻璃，不折射视频画面）。
extension View {
    func playerInfoCard() -> some View {
        padding(TwinSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .twinFrostedGlass(in: RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
    }
}

/// 播放页标题：同一套字号、最多三行、可选中复制；YouTube 直播可在左侧加标记。
struct PlayerTitle: View {
    let text: String
    var liveBadge = false
    var liveAccent: Color = TwinTheme.youtube

    var body: some View {
        if liveBadge {
            HStack(alignment: .firstTextBaseline, spacing: TwinSpacing.s) {
                liveMark
                titleText
            }
        } else {
            titleText
        }
    }

    private var titleText: some View {
        Text(text)
            .font(TwinFont.videoTitle)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var liveMark: some View {
        HStack(spacing: TwinSpacing.xs) {
            Circle().fill(Color.white).frame(width: 6, height: 6)
            Text("直播中").font(.system(size: TwinFont.Size.caption, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, TwinSpacing.s).frame(height: 20)
        .twinCapsule(.filled(liveAccent))
    }
}

/// 简介卡里的标签：同一套字号、中性胶囊和间距。
struct PlayerTagFlow: View {
    let tags: [String]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text("# \(tag)")
                    .font(TwinFont.meta)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, TwinSpacing.sPlus).frame(height: 24)
                    .twinCapsule(.neutral)
            }
        }
    }
}

/// 数据卡片网格：三个播放页共用同一列宽和间距。
struct PlayerStatGrid: View {
    struct Item: Hashable {
        var icon: String
        var title: String
        var value: String
    }
    let items: [Item]
    var accent: Color = TwinTheme.bilibili

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: TwinSpacing.s)], spacing: TwinSpacing.s) {
            ForEach(items, id: \.title) { item in
                StatTile(icon: item.icon, title: item.title, value: item.value, accent: accent)
            }
        }
    }
}
