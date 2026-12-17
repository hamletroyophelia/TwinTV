import SwiftUI

/// YouTube 首页的“管理分类”面板：拖动排序、显示 / 隐藏、新建与编辑自定义分类、动态调整的开关。改动立即生效。
struct YouTubeCategoryManager: View {
    /// 点分类名称时切到那个分类。
    var onPick: (String) -> Void = { _ in }
    @State private var store = YouTubeCategoryStore.shared
    @State private var newTitle = ""
    @State private var newQueries = ""
    @State private var editing: String?
    @State private var editTitle = ""
    @State private var editQueries = ""
    @State private var suggestions: [String] = []

    private let accent = TwinTheme.youtube

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("管理分类").font(.system(size: TwinFont.Size.large, weight: .semibold))
                Text("YouTube 首页").font(TwinFont.meta).foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认") { store.reset() }.controlSize(.small)
            }

            PanelSection(title: "动态调整") {
                PanelToggleRow(
                    title: "常用的排前面", caption: "按点开的次数自动排序（近期的更重要）；每次进入首页时调整，不会在眼前跳动",
                    isOn: $store.autoSort)
                Divider().padding(.leading, TwinSpacing.sPlus)
                PanelToggleRow(
                    title: "自动加入常看的频道", caption: "看过 3 次以上的频道出现在分类条末尾（最多 3 个），不常看了会自己消失",
                    isOn: $store.autoChannels)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(store.autoSort ? "分类（拖动调整默认顺序；使用次数相近时按这个顺序）" : "分类（拖动排序）")
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, TwinSpacing.xs)
                List {
                    ForEach(store.categories) { item in row(item) }
                        .onMove { store.move(from: $0, to: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(height: 280)
                .background(TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            }

            PanelSection(title: "新建分类") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("名称，例如 咖啡", text: $newTitle).textFieldStyle(.roundedBorder).frame(width: 120)
                        TextField("关键词，逗号分隔（可留空）", text: $newQueries).textFieldStyle(.roundedBorder)
                            .onSubmit(add)
                        Button("添加", action: add)
                            .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text("多个关键词的结果会穿插在一起；留空就用名称搜索。也可以在首页搜索后点“固定为分类”。")
                        .font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                    if !suggestions.isEmpty {
                        FlowLayout(spacing: 6) {
                            Text("常看的频道：").font(TwinFont.caption).foregroundStyle(.secondary).frame(height: 24)
                            ForEach(suggestions, id: \.self) { name in
                                Button {
                                    store.add(title: name, queries: [name], icon: "person.crop.circle.fill")
                                    reloadSuggestions()
                                } label: {
                                    Label(name, systemImage: "plus").font(.system(size: TwinFont.Size.caption, weight: .medium))
                                        .padding(.horizontal, 9).frame(height: 24)
                                        .twinCapsule(.neutral)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.twinPress)
                            }
                        }
                    }
                }
                .padding(TwinSpacing.sPlus)
            }
        }
        .padding(TwinSpacing.l)
        .frame(width: 420)
        .onAppear(perform: reloadSuggestions)
    }

    private func reloadSuggestions() { suggestions = store.frequentChannels(limit: 6) }

    private func add() {
        guard store.add(title: newTitle, queries: YouTubeCategoryStore.parseQueries(newQueries)) != nil else { return }
        newTitle = ""
        newQueries = ""
    }

    @ViewBuilder
    private func row(_ item: YouTubeCategory) -> some View {
        if editing == item.id {
            HStack(spacing: 6) {
                TextField("名称", text: $editTitle).textFieldStyle(.roundedBorder).frame(width: 100)
                TextField("关键词，逗号分隔", text: $editQueries).textFieldStyle(.roundedBorder).onSubmit { commit(item) }
                Button("完成") { commit(item) }.controlSize(.small)
            }
            .listRowBackground(Color.clear)
        } else {
            HStack(spacing: TwinSpacing.s) {
                Image(systemName: "line.3.horizontal").font(.system(size: TwinFont.Size.tiny)).foregroundStyle(.tertiary)
                Image(systemName: item.icon).font(TwinFont.label)
                    .foregroundStyle(item.hidden ? Color.secondary : TwinTheme.text(for: accent)).frame(width: 18)
                Button { if !item.hidden { onPick(item.id) } } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(TwinFont.body).foregroundStyle(item.hidden ? .secondary : .primary)
                        if !item.isBuiltin {
                            Text(item.queries.joined(separator: "、")).font(.system(size: TwinFont.Size.caption)).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !item.isBuiltin {
                    Button {
                        editTitle = item.title
                        editQueries = item.queries.joined(separator: ", ")
                        editing = item.id
                    } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).help("编辑名称与关键词")
                    Button(role: .destructive) { store.remove(item.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("删除")
                }
                Toggle("", isOn: Binding(get: { !item.hidden }, set: { store.setHidden(item.id, !$0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help(item.hidden ? "显示在首页" : "从首页隐藏")
            }
            .listRowBackground(Color.clear)
        }
    }

    private func commit(_ item: YouTubeCategory) {
        store.update(item.id, title: editTitle, queries: YouTubeCategoryStore.parseQueries(editQueries))
        editing = nil
    }
}
