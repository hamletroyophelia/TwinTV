import AppKit
import SwiftUI

/// 下载列表（侧栏“下载”打开的覆盖页）：进行中的在上，完成的在下。点完成的条目直接播放本地文件。
struct DownloadsView: View {
    let onSelect: (VideoCardItem) -> Void
    let onClose: () -> Void
    @State private var manager = DownloadManager.shared
    @State private var pendingDelete: DownloadItem?
    @Environment(\.openSettings) private var openSettings

    private var active: [DownloadItem] { manager.items.filter { $0.state != .done } }
    private var finished: [DownloadItem] { manager.items.filter { $0.state == .done } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                if manager.items.isEmpty {
                    TwinEmptyState(
                        systemImage: "arrow.down.circle",
                        message: "还没有下载。\n在哔哩哔哩视频或番剧的播放页点“下载”，下载好的可以离线观看。"
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
                }
                if !active.isEmpty {
                    sectionTitle("进行中", count: active.count)
                    ForEach(active) { row($0) }
                }
                if !finished.isEmpty {
                    sectionTitle("已完成", count: finished.count).padding(.top, active.isEmpty ? 0 : 10)
                    ForEach(finished) { row($0) }
                }
            }
            .padding(.horizontal, TwinSpacing.page)
            .padding(.bottom, 32)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
            .animation(TwinMotion.standard, value: manager.items.map(\.id))
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(TwinTheme.background.ignoresSafeArea())
        .confirmationDialog(
            "删除“\(pendingDelete?.displayTitle ?? "")”？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("移到废纸篓", role: .destructive) {
                if let item = pendingDelete { manager.remove(item.id, deleteFile: true) }
                pendingDelete = nil
            }
            Button("只从列表移除（保留文件）") {
                if let item = pendingDelete { manager.remove(item.id, deleteFile: false) }
                pendingDelete = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: TwinSpacing.m) {
            TwinBackButton(action: onClose)
            Text("下载").font(TwinFont.pageTitle)
            if manager.completedBytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: manager.completedBytes, countStyle: .file))
                    .font(TwinFont.meta).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                let folder = DownloadSettings.folder
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            } label: {
                Label("打开文件夹", systemImage: "folder").font(TwinFont.subTab)
                    .padding(.horizontal, TwinSpacing.m).frame(height: 32).contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .twinGlass(in: Capsule(), interactive: true)
            TwinIconButton(systemImage: "gearshape", help: "下载设置") { openSettings() }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.m)
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        Text("\(title) · \(count)").font(TwinFont.sectionTitle).foregroundStyle(.secondary).padding(.leading, TwinSpacing.xs)
    }

    private func row(_ item: DownloadItem) -> some View {
        HStack(spacing: TwinSpacing.mPlus) {
            RemoteImage(url: BiliImage.url(item.cover, BiliImage.horizontalExt), width: 160)
                .frame(width: 128, height: 72)
                .background(TwinTheme.fillStrong)
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.displayTitle).font(TwinFont.cardTitle).lineLimit(2)
                Text(detail(item)).font(TwinFont.meta).foregroundStyle(item.state == .failed ? TwinTheme.error : TwinTheme.fontGrey)
                    .lineLimit(1)
                if item.state != .done, item.state != .failed || item.total > 0 {
                    ProgressView(value: item.state == .merging ? 1 : item.progress)
                        .tint(TwinTheme.bilibili)
                        .animation(.linear(duration: 0.25), value: item.progress)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                switch item.state {
                case .done:
                    TwinIconButton(systemImage: "play.fill", help: "播放") { play(item) }
                    TwinIconButton(systemImage: "folder", help: "在访达中显示") { manager.reveal(item.id) }
                    TwinIconButton(systemImage: "trash", help: "删除…") { pendingDelete = item }
                case .failed, .paused:
                    TwinIconButton(
                        systemImage: item.state == .paused ? "play.fill" : "arrow.clockwise",
                        help: item.received > 0 ? "继续下载（从已下的位置接着下）" : "重试"
                    ) { manager.resume(item.id) }
                    TwinIconButton(systemImage: "trash", help: "删除任务和已下的部分") { manager.remove(item.id, deleteFile: false) }
                case .merging:
                    EmptyView()
                default:
                    TwinIconButton(systemImage: "pause.fill", help: "暂停") { manager.pause(item.id) }
                    TwinIconButton(systemImage: "trash", help: "删除任务和已下的部分") { manager.remove(item.id, deleteFile: false) }
                }
            }
        }
        .padding(TwinSpacing.m)
        .twinSurface()
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if item.state == .done { play(item) } }
    }

    private func detail(_ item: DownloadItem) -> String {
        let size = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        switch item.state {
        case .queued: return "排队中"
        case .downloading:
            return item.total > 0
                ? "\(item.qualityName) · \(size(item.received)) / \(size(item.total)) · \(Int(item.progress * 100))%" : "正在连接…"
        case .merging: return "正在合并音视频…"
        case .done: return [item.author, item.qualityName, size(item.total)].filter { !$0.isEmpty }.joined(separator: " · ")
        case .failed: return "失败：\(item.error)"
        case .paused:
            return item.total > 0 ? "已暂停 · \(size(item.received)) / \(size(item.total)) · \(Int(item.progress * 100))%" : "已暂停"
        }
    }

    private func play(_ item: DownloadItem) {
        onSelect(
            VideoCardItem(
                id: "dl-\(item.id)", cover: nil, title: item.title, author: item.author, viewCount: "", danmakuCount: "",
                rightBottomBadge: "", reason: "", promotionMark: nil,
                target: item.seasonID.map { .season(id: $0, epID: item.epID) } ?? .video(bvid: item.bvid)))
    }
}
