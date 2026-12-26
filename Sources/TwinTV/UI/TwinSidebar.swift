import SwiftUI

enum SidebarLayout {
    static let collapsedKey = "navigation.sidebarCollapsed"

    static func width(collapsed: Bool, scale: CGFloat) -> CGFloat {
        collapsed ? 60 : max(164, min(188, 164 + (scale - 1) * 80))
    }

    static func rowHeight(available: CGFloat, scale: CGFloat) -> CGFloat {
        let height: CGFloat = available < 595 ? 32 : (available < 680 ? 36 : 40)
        return max(height, (22 * scale).rounded() + 6)
    }
}

/// The column is independent of page identity. Changing its width only resizes the gallery.
struct TwinSidebar: View {
    typealias Section = MainView.Section
    let selection: Section
    @Binding var collapsed: Bool
    let bilibili: Bool
    let youtube: Bool
    let glassTint: Bool
    let queueCount: Int
    let downloadCount: Int
    let select: (Section) -> Void
    let commands: () -> Void
    let queue: () -> Void
    let downloads: () -> Void
    let settings: () -> Void

    @State private var hovered: Section?
    @State private var hovering = false
    @Namespace private var highlight

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous) }
    private var accent: Color { selection.isMusic ? Color.accentColor : selection.accent }

    var body: some View {
        GeometryReader { size in
            let row = SidebarLayout.rowHeight(available: size.size.height, scale: TwinTextScale.current)
            let gap = size.size.height < 595 ? TwinSpacing.s : TwinSpacing.l
            VStack(spacing: TwinSpacing.s) {
                header
                ScrollView {
                    VStack(spacing: gap) {
                        if bilibili { group(youtube: false, sections: [.home, .dynamic, .mine], height: row) }
                        if youtube { group(youtube: true, sections: [.ytHome, .ytSubscriptions, .ytLibrary], height: row) }
                        if bilibili || youtube {
                            Divider().padding(.horizontal, TwinSpacing.s)
                            navigation(.music, height: row)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, TwinSpacing.xs)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity)
                Divider().padding(.horizontal, TwinSpacing.s)
                VStack(spacing: 2) {
                    if collapsed { tool("命令面板", icon: "command", shortcut: "⌘K", height: row, action: commands) }
                    tool("播放清单", icon: "list.bullet.rectangle", shortcut: "⌘L", count: queueCount, height: row, action: queue)
                    if bilibili {
                        tool("下载", icon: "arrow.down.circle", shortcut: "⌘J", count: downloadCount, height: row, action: downloads)
                    }
                    tool("设置", icon: "gearshape", shortcut: "⌘,", height: row, action: settings)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, TwinSpacing.s)
            .padding(.vertical, TwinSpacing.sPlus)
        }
        .frame(width: SidebarLayout.width(collapsed: collapsed, scale: TwinTextScale.current))
        .background {
            TwinVibrancyView(material: .sidebar, blendingMode: .behindWindow).clipShape(shape)
        }
        .twinSpecularGlass(in: shape, accent: glassTint ? accent : nil, hovered: hovering)
        .onHover { hovering = $0 }
        .animation(TwinMotion.hover, value: hovering)
        .animation(TwinMotion.quick, value: selection)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.inset)
        .padding(.leading, TwinSpacing.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("主导航")
    }

    private var header: some View {
        HStack(spacing: 2) {
            if !collapsed {
                Text("TwinTV")
                    .font(.system(size: TwinFont.Size.large, weight: .bold, design: .rounded))
                    .foregroundStyle(TwinTheme.textStrong)
                    .padding(.leading, TwinSpacing.s)
                Spacer(minLength: 0)
                headerButton("command", label: "命令面板", help: "命令面板（⌘K）", action: commands)
            }
            let label = collapsed ? "展开侧栏" : "收起侧栏"
            headerButton("sidebar.left", label: label, help: label + "（⌃⌘S）") {
                withAnimation(TwinMotion.quick) { collapsed.toggle() }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
    }

    private func headerButton(_ icon: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 29, height: 29)
                .twinHoverPill(accent: accent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.twinPress)
        .accessibilityLabel(label)
        .help(help)
    }

    private func group(youtube: Bool, sections: [Section], height: CGFloat) -> some View {
        let name = youtube ? "YouTube" : "哔哩哔哩"
        return VStack(spacing: 3) {
            HStack(spacing: TwinSpacing.s) {
                Group {
                    if youtube {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(TwinTheme.youtube)
                            .frame(width: 22, height: 15)
                            .overlay {
                                Image(systemName: "play.fill").font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white).offset(x: 0.5)
                            }
                    } else {
                        biliMark
                    }
                }
                .frame(width: 24)
                if !collapsed {
                    Text(name).font(TwinFont.subTab.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 26)
            .padding(.horizontal, collapsed ? 0 : TwinSpacing.sPlus)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isHeader)
            .help(name)
            ForEach(sections, id: \.self) { item in navigation(item, height: height) }
        }
    }

    private var biliMark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(lineWidth: 1.8).frame(width: 19, height: 13).offset(y: 2)
            HStack(spacing: 5) {
                Capsule().frame(width: 2, height: 4)
                Capsule().frame(width: 2, height: 4)
            }.offset(y: 2)
            HStack(spacing: TwinSpacing.s) {
                Capsule().frame(width: 1.8, height: 5).rotationEffect(.degrees(-40))
                Capsule().frame(width: 1.8, height: 5).rotationEffect(.degrees(40))
            }.offset(y: -6.5)
        }
        .foregroundStyle(TwinTheme.bilibili)
    }

    private func navigation(_ item: Section, height: CGFloat) -> some View {
        let active = item == selection
        let tint = item.isMusic ? Color.accentColor : item.accent
        let name = item.isMusic ? "音乐空间" : (item.isYouTube ? "YouTube · " : "哔哩哔哩 · ") + item.title
        let index = (Section.allCases.firstIndex(of: item) ?? 0) + 1
        return Button { select(item) } label: {
            HStack(spacing: TwinSpacing.s) {
                Image(systemName: item.fallback)
                    .font(.system(size: 17, weight: active ? .semibold : .regular))
                    .symbolVariant(active ? .fill : .none)
                    .frame(width: 24)
                if !collapsed {
                    Text(item.title).font(.system(size: TwinFont.Size.lead, weight: active ? .semibold : .medium))
                    Spacer(minLength: 0)
                    if hovered == item {
                        Text("⌘\(index)").font(TwinFont.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(active ? TwinTheme.text(for: tint) : TwinTheme.textStrong)
            .padding(.horizontal, collapsed ? 0 : TwinSpacing.sPlus)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .matchedGeometryEffect(id: "selection", in: highlight)
                } else if hovered == item {
                    RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous).fill(TwinTheme.fillStrong)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: TwinRadius.card))
        }
        .buttonStyle(.twinPress)
        .onHover { inside in
            if inside { hovered = item } else if hovered == item { hovered = nil }
        }
        .animation(TwinMotion.hover, value: hovered)
        .help("\(name)（⌘\(index)）")
        .accessibilityLabel(name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func tool(_ name: String, icon: String, shortcut: String, count: Int = 0, height: CGFloat,
                      action: @escaping () -> Void) -> some View {
        let badge = count > 99 ? "99+" : String(count)
        let description = count > 0 ? "\(name)（\(count)）" : name
        return Button(action: action) {
            HStack(spacing: TwinSpacing.s) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(count > 0 ? TwinTheme.text(for: accent) : .secondary)
                    .frame(width: 24)
                    .overlay(alignment: .topTrailing) {
                        if collapsed && count > 0 {
                            Circle().fill(accent).frame(width: 7, height: 7).offset(x: 3, y: -1)
                        }
                    }
                if !collapsed {
                    Text(name).font(TwinFont.subTab).lineLimit(1)
                    Spacer(minLength: 0)
                    if count > 0 {
                        Text(badge).font(TwinFont.stat).foregroundStyle(TwinTheme.text(for: accent))
                            .padding(.horizontal, 6).frame(minWidth: 21, minHeight: 19)
                            .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: TwinRadius.small))
                    } else {
                        Text(shortcut).font(TwinFont.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, collapsed ? 0 : TwinSpacing.sPlus)
            .frame(maxWidth: .infinity)
            .frame(height: min(height, 35))
            .contentShape(Rectangle())
            .twinHoverPill(accent: accent)
        }
        .buttonStyle(.twinPress)
        .accessibilityLabel(description)
        .help("\(description)  \(shortcut)")
    }
}
