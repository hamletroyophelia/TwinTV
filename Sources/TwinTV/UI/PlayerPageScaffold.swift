import SwiftUI

/// 非全屏播放页的左右分栏。画面按 16:9 尽量占满左栏的可见高度，侧栏只留到放得下标签。
enum PlayerPageLayout {
    /// 「相关推荐」这类标签的最小宽度。窗口再窄也不把侧栏挤没。
    static let sideMin: CGFloat = 300
    /// 左栏里画面左右的留白。比页面通用边距更窄，画面贴着左栏。
    static let contentInset: CGFloat = TwinSpacing.s

    struct Columns: Equatable {
        var main: CGFloat
        var side: CGFloat
        var contentWidth: CGFloat
    }

    static func columns(in window: CGSize, showsBackButton: Bool) -> Columns {
        let horizontalChrome = TwinSpacing.inset * 2
        let available = max(0, window.width - horizontalChrome)
        let top: CGFloat = showsBackButton ? 52 : TwinSpacing.inset
        let playerHeightBudget = max(0, window.height - top - TwinSpacing.xl)
        let mainForFullHeight = playerHeightBudget * 16 / 9 + contentInset * 2
        let side = min(available, max(sideMin, available - mainForFullHeight))
        let main = max(0, available - side)
        return Columns(main: main, side: side, contentWidth: max(0, main - contentInset * 2))
    }
}

/// 所有播放页（B 站视频、番剧、直播、YouTube）共用的布局，照 wiliwili `player_activity.xml`：
/// 左侧可滚动的播放器与信息，右侧实色底的侧栏（标签页）。返回按钮在左上角。
/// Esc 由主窗口按最上面一层处理，避免被盖住的播放页也一起关掉。
///
/// 非全屏时画面占左栏：宽度跟出 16:9 后尽量顶到这一屏的高度，侧栏退到 `PlayerPageLayout.sideMin`。
/// 播放器顶边在无独立返回键时与右侧面板对齐。
struct PlayerPageScaffold<Main: View, Side: View>: View {
    let onClose: () -> Void
    var showsBackButton = true
    @ViewBuilder let main: Main
    @ViewBuilder let side: Side

    var body: some View {
        GeometryReader { geo in
            let columns = PlayerPageLayout.columns(in: geo.size, showsBackButton: showsBackButton)
            HStack(spacing: TwinSpacing.inset) {
                ScrollView {
                    // 内容宽度固定为左栏宽度减去边距：子视图只能在这个宽度内换行或收缩，
                    // 不会把整列撑宽后被居中裁掉（之前窗口变窄时左侧标题被切掉的原因）。
                    VStack(alignment: .leading, spacing: TwinSpacing.mPlus) { main }
                        .frame(width: columns.contentWidth, alignment: .leading)
                        .padding(.horizontal, PlayerPageLayout.contentInset)
                        // 有独立返回键时给它让出位置；否则播放器顶边与右侧面板顶边对齐（之前多空出约 40pt）。
                        .padding(.top, showsBackButton ? 52 : TwinSpacing.inset)
                        .padding(.bottom, TwinSpacing.xl)
                }
                .frame(width: columns.main)
                .clipped()

                VStack(spacing: 0) { side }
                    .padding(.top, TwinSpacing.sPlus)
                    .frame(width: columns.side)
                    .frame(maxHeight: .infinity)
                    // 统一隔离玻璃：保留玻璃高光描边、光泽层次与轻投影，但不使用 Liquid Glass 的广域边缘折射，
                    // 彻底避免把左侧视频的亮色画面与彩色弹幕折射到右侧面板边缘。
                    .twinFrostedGlass(in: RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
                    .padding(.vertical, TwinSpacing.inset)
                    .padding(.trailing, TwinSpacing.inset)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(width: geo.size.width, alignment: .leading)
        }
        .background(TwinTheme.background)
        .overlay(alignment: .topLeading) {
            if showsBackButton {
                TwinBackButton(action: onClose).padding(.top, 40).padding(.leading, TwinSpacing.page)
            }
        }
    }
}

/// 播放器卡片：16:9、黑底、圆角与柔和阴影；加载与错误状态叠在画面中央。
struct PlayerCard<Content: View>: View {
    /// 左栏里按宽度排出 16:9。小窗已经有固定外框，改成放进外框，不再按页面宽度把高度撑出去。
    var fillsColumn = true
    @ViewBuilder let content: Content

    @ViewBuilder
    var body: some View {
        framed
            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.player, style: .continuous))
            .twinShadow(.card)
    }

    @ViewBuilder
    private var framed: some View {
        if fillsColumn {
            card
                // 明确吃满左栏宽度，高度按 16:9 跟出来。不写这一句时，滚动列里的画面会缩回播放器的固有尺寸。
                .frame(maxWidth: .infinity)
                .aspectRatio(16 / 9, contentMode: .fit)
        } else {
            MiniPictureLayout { card }
        }
    }

    private var card: some View {
        ZStack {
            Color.black
            content
        }
    }
}

/// 小窗里的画面：父视图给了宽和高时，16:9 放进这个外框并居中，不再按宽度把卡片撑得比外框高。
private struct MiniPictureLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MiniPlayerMetrics.fittedPicture(width: proposal.width, height: proposal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = MiniPlayerMetrics.fittedPicture(width: bounds.width, height: bounds.height)
        let origin = CGPoint(
            x: bounds.minX + (bounds.width - size.width) / 2,
            y: bounds.minY + (bounds.height - size.height) / 2)
        child.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: size.width, height: size.height))
    }
}

/// 侧栏顶部的标签栏行：宽度够时严格水平居中，标签过多溢出时自动切换为可横向滚动且两端留出边距，避免裁切。
struct SidePanelTabs<T: Hashable>: View {
    let tabs: [T]
    @Binding var selection: T
    let title: KeyPath<T, String>

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabBar
                .frame(maxWidth: .infinity, alignment: .center)
            ScrollView(.horizontal, showsIndicators: false) {
                tabBar
            }
        }
        .padding(.top, TwinSpacing.xs)
        .padding(.bottom, TwinSpacing.s)
    }

    private var tabBar: some View {
        TwinTabBar(tabs: tabs, selection: $selection, title: title, compact: true, frosted: true)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, TwinSpacing.s)
    }
}

/// 侧栏列表里的一行可选项（分 P、选集）：选中为粉色字加淡粉底。
struct SelectableRow<Trailing: View>: View {
    let title: String
    let selected: Bool
    @ViewBuilder let trailing: Trailing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                trailing
            }
            .font(TwinFont.body)
            .foregroundStyle(selected ? TwinTheme.bilibiliText : .primary)
            .padding(.horizontal, TwinSpacing.m)
            .padding(.vertical, 9)
            .background(
                selected ? TwinTheme.bilibili.opacity(0.12) : .clear,
                in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: TwinRadius.control))
        }
        .buttonStyle(.twinPress)
    }
}
