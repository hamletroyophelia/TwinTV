import SwiftUI

/// 番剧 / 影视的索引页：顶部是筛选条（收起时只显示排序与已选条件，展开后每组筛选项一行），下面是结果网格。
/// 筛选项由接口下发，换类型（番剧 / 国创 / 电影……）时重新取；每个类型各自记住上次的筛选。
struct PGCIndexView: View {
    let kind: PGCIndexKind
    let onSelect: (VideoCardItem) -> Void

    @State private var condition: PGCIndexCondition?
    @State private var failed = false
    /// 参数名 → 选中的 keyword。
    @State private var selection: [String: String] = [:]
    @State private var order = ""
    @State private var feed: FeedPresenter?
    @State private var expanded = true

    private var storageKey: String { "pgc.index.\(kind.rawValue)" }

    var body: some View {
        Group {
            if let feed {
                VideoGridView(presenter: feed, onSelect: onSelect).id(ObjectIdentifier(feed))
            } else if failed {
                TwinEmptyState(
                    systemImage: "exclamationmark.triangle", message: "筛选条件加载失败", actionTitle: "重试"
                ) { Task { await load() } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TwinSkeletonGrid()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { if condition != nil { filterBar } }
        .task(id: kind) { await load() }
    }

    // MARK: - 数据

    private func load() async {
        failed = false
        condition = nil
        feed = nil
        guard let loaded = try? await BiliAPI.getPGCIndexCondition(kind), !Task.isCancelled else {
            failed = !Task.isCancelled
            return
        }
        // 恢复这个类型上次的筛选；接口里已经没有的选项丢掉。
        let saved = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        var restored: [String: String] = [:]
        for filter in loaded.filters {
            if let keyword = saved[filter.field], filter.values.contains(where: { $0.keyword == keyword }) {
                restored[filter.field] = keyword
            }
        }
        let savedOrder = saved["__order"] ?? ""
        selection = restored
        order = loaded.orders.contains { $0.field == savedOrder } ? savedOrder : (loaded.orders.first?.field ?? "0")
        condition = loaded
        rebuild()
    }

    private func rebuild() {
        var saved = selection.filter { $0.value != "-1" }
        saved["__order"] = order
        UserDefaults.standard.set(saved, forKey: storageKey)
        feed = .pgcIndex(kind, order: order, selection: selection)
    }

    private func selected(_ filter: PGCIndexFilter) -> String { selection[filter.field] ?? "-1" }

    private func pick(_ filter: PGCIndexFilter, _ keyword: String) {
        guard selected(filter) != keyword else { return }
        if keyword == "-1" { selection[filter.field] = nil } else { selection[filter.field] = keyword }
        rebuild()
    }

    /// 已选的条件（不含“全部”）。
    private var active: [(filter: PGCIndexFilter, name: String)] {
        (condition?.filters ?? []).compactMap { filter in
            let keyword = selected(filter)
            guard keyword != "-1", let value = filter.values.first(where: { $0.keyword == keyword }) else { return nil }
            return (filter, value.name)
        }
    }

    // MARK: - 筛选条

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.s) {
            HStack(spacing: TwinSpacing.s) {
                if let orders = condition?.orders, !orders.isEmpty {
                    TwinFilterMenu(
                        systemImage: "arrow.up.arrow.down", options: orders,
                        selection: Binding(
                            get: { orders.first { $0.field == order } ?? orders[0] },
                            set: { order = $0.field; rebuild() }),
                        title: \.name)
                }
                Button {
                    withAnimation(TwinMotion.standard) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease").font(.system(size: TwinFont.Size.caption, weight: .semibold))
                        Text(active.isEmpty ? "筛选" : "筛选 · \(active.count)").font(TwinFont.label)
                        Image(systemName: "chevron.down").font(.system(size: TwinFont.Size.micro, weight: .bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .foregroundStyle(active.isEmpty ? Color.primary : TwinTheme.bilibiliText)
                    .padding(.horizontal, TwinSpacing.m)
                    .frame(height: 28)
                    .contentShape(Capsule())
                }
                .buttonStyle(.twinPress)
                .twinGlass(in: Capsule(), interactive: true)

                // 收起时把已选的条件摆出来，点一下就取消那一项。
                if !expanded {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(active, id: \.filter.field) { item in
                                Button { pick(item.filter, "-1") } label: {
                                    HStack(spacing: TwinSpacing.xs) {
                                        Text(item.name).font(TwinFont.label)
                                        Image(systemName: "xmark").font(.system(size: TwinFont.Size.nano, weight: .bold))
                                    }
                                    .foregroundStyle(TwinTheme.bilibiliText)
                                    .padding(.horizontal, TwinSpacing.sPlus)
                                    .frame(height: 26)
                                    .twinCapsule(.tinted(TwinTheme.bilibili))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.twinPress)
                                .help("取消“\(item.filter.name)：\(item.name)”")
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if !active.isEmpty {
                    Button("重置") {
                        selection = [:]
                        rebuild()
                    }
                    .buttonStyle(.twinPress)
                    .font(TwinFont.label)
                    .foregroundStyle(.secondary)
                }
            }
            if expanded, let filters = condition?.filters {
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    ForEach(filters) { filterRow($0) }
                }
                .padding(.vertical, TwinSpacing.s)
                .twinSurface(radius: TwinRadius.player)
                // 网格从筛选面板下面滚过：垫一层背景，文字不会和后面的封面搅在一起。
                .background(TwinTheme.background.opacity(0.92), in: RoundedRectangle(cornerRadius: TwinRadius.player, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, TwinSpacing.page - 8)
        .padding(.bottom, TwinSpacing.s)
    }

    /// 一组筛选项：左边是名称，右边是可横向滚动的选项。
    private func filterRow(_ filter: PGCIndexFilter) -> some View {
        HStack(spacing: 6) {
            Text(filter.name)
                .font(TwinFont.label)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(filter.values, id: \.keyword) { value in
                        let on = selected(filter) == value.keyword
                        Button { pick(filter, value.keyword) } label: {
                            Text(value.name)
                                .font(.system(size: TwinFont.Size.small, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? TwinTheme.bilibiliText : TwinTheme.textSoft)
                                .padding(.horizontal, TwinSpacing.sPlus)
                                .frame(height: 26)
                                .twinCapsule(on ? .tinted(TwinTheme.bilibili) : .clear)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.twinPress)
                    }
                }
                .padding(.trailing, TwinSpacing.m)
            }
        }
        .padding(.leading, 6)
    }
}

/// 首页“追番”“影视”标签的内容：二级标签“推荐 + 各类型的索引”。推荐是原来的首页推荐流，索引可按分类筛选。
struct PGCTabView: View {
    enum Tab: Hashable {
        case recommend
        case index(PGCIndexKind)

        var title: String {
            switch self {
            case .recommend: "推荐"
            case .index(let kind): kind.title
            }
        }
    }

    let cinema: Bool
    let recommend: FeedPresenter
    let onSelect: (VideoCardItem) -> Void
    @State private var tab: Tab = .recommend

    private var tabs: [Tab] { [.recommend] + (cinema ? PGCIndexKind.cinema : PGCIndexKind.anime).map { .index($0) } }

    var body: some View {
        Group {
            switch tab {
            case .recommend:
                VideoGridView(presenter: recommend, onSelect: onSelect)
            case .index(let kind):
                PGCIndexView(kind: kind, onSelect: onSelect).id(kind)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                TwinTabBar(tabs: tabs, selection: $tab, title: \.title, compact: true)
                Spacer()
            }
            .padding(.horizontal, TwinSpacing.page - 8)
            .padding(.bottom, 6)
        }
    }
}
