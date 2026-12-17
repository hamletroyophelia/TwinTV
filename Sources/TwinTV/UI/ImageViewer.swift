import AppKit
import SwiftUI

/// 打开图片查看器的动作，由 MainView 注入；评论等任何位置点图片都可以调用。
struct OpenImagesAction: Sendable {
    var action: @MainActor ([URL], Int) -> Void = { _, _ in }
    @MainActor func callAsFunction(_ urls: [URL], _ index: Int) { if !urls.isEmpty { action(urls, index) } }
}

extension EnvironmentValues {
    @Entry var openImages = OpenImagesAction()
}

/// 图片查看器：盖住整个窗口，深色底，图片按窗口大小等比显示。
/// ← → 翻页，Esc 或点空白处关闭；右上角可以复制、存到“下载”、在浏览器里打开原图。
struct ImageViewer: View {
    @State var state: ImageViewerState
    let onClose: () -> Void
    @State private var notice: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            TwinTheme.scrimStrong.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)

            if let url = state.current {
                // 原图可能很大：按 2400 像素宽解码，足够铺满窗口又不占太多内存。
                RemoteImage(url: url, contentMode: .fit, width: 1200)
                    .id(url)
                    .padding(.horizontal, 72)
                    .padding(.vertical, 56)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            HStack {
                arrow("chevron.left", help: "上一张（←）", enabled: state.canGoBack) { step(-1) }
                Spacer()
                arrow("chevron.right", help: "下一张（→）", enabled: state.canGoForward) { step(1) }
            }
            .padding(.horizontal, TwinSpacing.l)

            VStack {
                HStack(spacing: TwinSpacing.s) {
                    if state.urls.count > 1 {
                        Text("\(state.index + 1) / \(state.urls.count)")
                            .font(TwinFont.stat).foregroundStyle(TwinTheme.playerPrimaryText)
                            .padding(.horizontal, TwinSpacing.m).frame(height: 30)
                            .twinCapsule(.onMedia)
                    }
                    Spacer()
                    tool("doc.on.doc", help: "复制图片") { copy() }
                    tool("arrow.down.to.line", help: "存到“下载”文件夹") { save() }
                    tool("safari", help: "在浏览器里打开原图") { if let url = state.current { NSWorkspace.shared.open(url) } }
                    tool("xmark", help: "关闭（Esc）", action: onClose)
                }
                Spacer()
                if let notice {
                    Text(notice).font(TwinFont.body).foregroundStyle(TwinTheme.playerPrimaryText)
                        .padding(.horizontal, TwinSpacing.l).frame(height: 32)
                        .twinCapsule(.onMedia).transition(.opacity)
                }
            }
            .padding(.horizontal, TwinSpacing.l)
            .padding(.top, TwinSpacing.titleBar)
            .padding(.bottom, TwinSpacing.xl)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("图片查看器，第 \(state.index + 1) 张，共 \(state.urls.count) 张")
    }

    private func step(_ delta: Int) {
        withAnimation(TwinMotion.fade) { state.step(delta) }
    }

    private func arrow(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        TwinIconButton(systemImage: symbol, size: 40, help: help, action: action)
            .opacity(enabled ? 1 : 0)
            .disabled(!enabled)
            .environment(\.colorScheme, .dark)
    }

    private func tool(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        TwinIconButton(systemImage: symbol, size: 32, help: help, action: action).environment(\.colorScheme, .dark)
    }

    private func show(_ text: String) {
        withAnimation(TwinMotion.standard) { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(TwinMotion.standard) { if notice == text { notice = nil } }
        }
    }

    /// 取当前这张的原始数据（与图片缓存同一个会话：刚看过的图从磁盘缓存取，不再下载）。
    private func fetch() async -> (Data, URL)? {
        guard let url = state.current, let data = await ImagePipeline.shared.data(for: url) else { return nil }
        return (data, url)
    }

    private func copy() {
        Task {
            guard let (data, _) = await fetch(), let image = NSImage(data: data) else { return show("复制失败") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            show("已复制图片")
        }
    }

    private func save() {
        Task {
            guard let (data, url) = await fetch() else { return show("保存失败") }
            let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            var name = url.lastPathComponent.isEmpty ? "image.jpg" : url.lastPathComponent
            if !name.contains(".") { name += ".jpg" }
            var dest = folder.appendingPathComponent(name)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                dest = folder.appendingPathComponent("\(base) \(n).\(ext)")
                n += 1
            }
            do {
                try data.write(to: dest)
                show("已保存到“下载”：\(dest.lastPathComponent)")
            } catch {
                show("保存失败：\(error.localizedDescription)")
            }
        }
    }
}
