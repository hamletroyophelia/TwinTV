import SwiftUI

/// 侧栏打开的跨平台视频清单（播放队列）页面：支持 B 站视频、番剧、YouTube 混合排队、调序与一键连播。
struct PlayQueueView: View {
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void
    @State private var store = PlayQueueStore.shared
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                QueueLoadingStatus(store: store)
                if store.items.isEmpty {
                    TwinEmptyState(
                        systemImage: "list.bullet.rectangle.portrait",
                        message: "播放清单是空的。\n在任意视频卡片上右键选择“加入播放清单”或“下一首播放”，支持 B 站与 YouTube 混合连播。"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                } else {
                    ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                        row(item, index: index, total: store.items.count)
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.bottom, 32)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
            .animation(TwinMotion.standard, value: store.items.map(\.id))
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(TwinTheme.background.ignoresSafeArea())
        .queueClearConfirmation($confirmClear, store: store)
    }

    private var header: some View {
        HStack(spacing: TwinSpacing.m) {
            TwinBackButton(action: onClose)
            Text("播放清单").font(TwinFont.pageTitle)
            if !store.items.isEmpty {
                Text("共 \(store.items.count) 个视频")
                    .font(TwinFont.meta).foregroundStyle(.secondary)
            }
            Spacer()
            if !store.items.isEmpty {
                Button {
                    if let target = store.firstPlayable { play(target) }
                } label: {
                    Label("开始播放", systemImage: "play.fill").font(TwinFont.subTab)
                        .padding(.horizontal, TwinSpacing.m).frame(height: 32).contentShape(Capsule())
                }
                .buttonStyle(.twinPress)
                .twinGlass(in: Capsule(), interactive: true)
                .disabled(store.firstPlayable == nil)

                Button {
                    confirmClear = true
                } label: {
                    Label("清空", systemImage: "trash").font(TwinFont.subTab)
                        .padding(.horizontal, TwinSpacing.m).frame(height: 32).contentShape(Capsule())
                }
                .buttonStyle(.twinPress)
                .twinGlass(in: Capsule(), interactive: true)
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.m)
    }

    private func row(_ item: PlayQueueItem, index: Int, total: Int) -> some View {
        let isCurrent = store.currentID == item.id
        let accent = item.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili
        return HStack(spacing: TwinSpacing.mPlus) {
            Text("\(index + 1)")
                .font(.system(size: TwinFont.Size.small, weight: .semibold, design: .monospaced))
                .foregroundStyle(isCurrent ? TwinTheme.text(for: accent) : TwinTheme.fontGrey)
                .frame(width: 24, alignment: .trailing)
            RemoteImage(url: store.isEnabled(item) ? item.cover : nil, width: 160)
                .frame(width: 128, height: 72)
                .background(TwinTheme.fillStrong)
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(TwinFont.cardTitle)
                    .foregroundStyle(isCurrent ? TwinTheme.text(for: accent) : .primary)
                    .lineLimit(2)
                HStack(spacing: TwinSpacing.s) {
                    Text(item.platformLabel)
                        .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                        .foregroundStyle(TwinTheme.text(for: accent))
                        .padding(.horizontal, 6).frame(height: 18)
                        .twinCapsule(.tinted(accent))
                    if !item.author.isEmpty {
                        Text(item.author).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
                    }
                    if !item.durationText.isEmpty {
                        Text(item.durationText).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                    }
                    if !store.isEnabled(item) {
                        Text("平台已关闭").font(TwinFont.small).foregroundStyle(.secondary)
                    } else if isCurrent {
                        Text("播放位置")
                            .font(.system(size: TwinFont.Size.tiny, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).frame(height: 18)
                            .twinCapsule(.filled(accent))
                    }
                }
            }
            Spacer(minLength: TwinSpacing.s)
            HStack(spacing: 6) {
                TwinIconButton(systemImage: "play.fill", help: "播放") { play(item) }.disabled(!store.isEnabled(item))
                if index > 0 {
                    TwinIconButton(systemImage: "chevron.up", help: "上移") { store.moveUp(id: item.id) }
                }
                if index + 1 < total {
                    TwinIconButton(systemImage: "chevron.down", help: "下移") { store.moveDown(id: item.id) }
                }
                TwinIconButton(systemImage: "xmark", help: "移出清单") { store.remove(id: item.id) }
            }
        }
        .padding(TwinSpacing.m)
        .twinSurface()
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { play(item) }
    }

    private func play(_ item: PlayQueueItem) {
        guard store.isEnabled(item) else { return }
        store.markPlaying(kind: item.kind)
        onSelect(item.cardItem)
    }
}

/// 播放页右侧栏内的紧凑播放清单（B 站视频、番剧、YouTube 播放页共用）。
struct PlayQueuePanel: View {
    let currentItem: PlayQueueItem?
    let onOpenCard: (VideoCardItem) -> Void
    @State private var store = PlayQueueStore.shared
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.s) {
                Text("共 \(store.items.count) 项").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                Spacer()
                if let currentItem, !store.contains(id: currentItem.id) {
                    Button {
                        store.append(currentItem)
                        store.markPlaying(kind: currentItem.kind)
                    } label: {
                        Label("加入当前", systemImage: "plus")
                            .font(TwinFont.caption)
                            .padding(.horizontal, TwinSpacing.s).frame(height: 24)
                            .twinCapsule(.neutral)
                    }
                    .buttonStyle(.twinPress)
                }
                if !store.items.isEmpty {
                    Button("清空") { confirmClear = true }
                        .queueClearConfirmation($confirmClear, store: store)
                        .buttonStyle(.plain)
                        .font(TwinFont.caption)
                        .foregroundStyle(TwinTheme.fontGrey)
                }
            }
            .padding(.horizontal, TwinSpacing.m)
            .padding(.vertical, TwinSpacing.s)

            QueueLoadingStatus(store: store)
            if store.items.isEmpty {
                TwinEmptyState(
                    systemImage: "list.bullet.rectangle.portrait",
                    message: "播放清单暂无视频\n在卡片上右键可加入清单"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: TwinSpacing.s) {
                        ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                            compactRow(item, index: index, total: store.items.count)
                        }
                    }
                    .padding(.horizontal, TwinSpacing.m)
                    .padding(.bottom, TwinSpacing.m)
                }
            }
        }
    }

    private func compactRow(_ item: PlayQueueItem, index: Int, total: Int) -> some View {
        let isCurrent = store.currentID == item.id
        let accent = item.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili
        return HStack(spacing: TwinSpacing.s) {
            Button {
                store.markPlaying(kind: item.kind)
                onOpenCard(item.cardItem)
            } label: {
                HStack(spacing: TwinSpacing.s) {
                    RemoteImage(url: store.isEnabled(item) ? item.cover : nil, width: 120)
                        .frame(width: 76, height: 44)
                        .background(TwinTheme.fillStrong)
                        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(TwinFont.small)
                            .foregroundStyle(isCurrent ? TwinTheme.text(for: accent) : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: TwinSpacing.xs) {
                            Text(item.platformLabel)
                                .font(.system(size: TwinFont.Size.nano, weight: .semibold))
                                .foregroundStyle(TwinTheme.text(for: accent))
                            if !item.author.isEmpty {
                                Text(item.author).font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!store.isEnabled(item))
            .help(store.isEnabled(item) ? "播放" : "平台已关闭")

            VStack(spacing: 2) {
                if index > 0 {
                    Button { store.moveUp(id: item.id) } label: {
                        Image(systemName: "chevron.up").font(.system(size: TwinFont.Size.tiny))
                            .frame(width: 18, height: 14)
                    }
                    .buttonStyle(.plain)
                    .twinIconLabel("上移")
                    .foregroundStyle(TwinTheme.fontGrey)
                }
                if index + 1 < total {
                    Button { store.moveDown(id: item.id) } label: {
                        Image(systemName: "chevron.down").font(.system(size: TwinFont.Size.tiny))
                            .frame(width: 18, height: 14)
                    }
                    .buttonStyle(.plain)
                    .twinIconLabel("下移")
                    .foregroundStyle(TwinTheme.fontGrey)
                }
            }
            Button { store.remove(id: item.id) } label: {
                Image(systemName: "xmark").font(.system(size: TwinFont.Size.tiny))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .foregroundStyle(TwinTheme.fontGrey)
            .help("移出清单")
        }
        .padding(TwinSpacing.s)
        .background(isCurrent ? accent.opacity(0.12) : TwinTheme.fill, in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
    }
}


private struct QueueLoadingStatus: View {
    let store: PlayQueueStore

    var body: some View {
        if let error = store.saveError {
            HStack {
                Text(error).font(TwinFont.small)
                Button("重试保存") { store.retrySave() }
            }.padding(TwinSpacing.s)
        }
        if store.filling || store.pageError != nil {
            HStack(spacing: TwinSpacing.s) {
                if store.filling {
                    ProgressView().controlSize(.small)
                    Text("正在加载后续视频…").font(TwinFont.small)
                } else if let error = store.pageError {
                    Text(error).font(TwinFont.small).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if store.canRetryPage { Button("重试") { store.retryPage() } }
                Button(store.filling ? "停止" : "关闭") { store.stopFilling() }
            }
            .controlSize(.small)
            .padding(TwinSpacing.s)
            .twinSurface(radius: TwinRadius.control)
            .padding(.horizontal, TwinSpacing.s)
        }
    }
}

extension View {
    func queueClearConfirmation(_ presented: Binding<Bool>, store: PlayQueueStore) -> some View {
        confirmationDialog("清空播放清单？", isPresented: presented) {
            Button("清空全部 \(store.items.count) 项", role: .destructive) { store.clear() }
            Button("取消", role: .cancel) {}
        } message: { Text("将移除两个平台的全部待播视频和音乐，保留已下载的文件。") }
    }
}
