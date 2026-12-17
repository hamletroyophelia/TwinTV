import SwiftUI

/// 播放器右侧栏弹出的原生 GIF 制作面板：可选时长、帧率、分辨率宽度、弹幕叠加，并支持一键录制 A-B 区间。
struct GIFMakerPopover: View {
    let model: PlaybackControlsModel
    let onDismiss: () -> Void
    @State private var preset = GIFPreset.saved

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Label("制作 GIF", systemImage: "rectangle.stack.badge.play")
                    .font(TwinFont.sectionTitle)
                Spacer()
                Text("⌘⇧G")
                    .font(.system(size: TwinFont.Size.caption, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: TwinSpacing.s) {
                optionRow(title: "录制时长") {
                    ForEach(GIFPreset.durationOptions, id: \.self) { sec in
                        optionChip(
                            title: "\(Int(sec)) 秒",
                            selected: Int(preset.duration.rounded()) == Int(sec)
                        ) {
                            preset.duration = sec
                        }
                    }
                }

                optionRow(title: "帧率") {
                    ForEach(GIFPreset.fpsOptions, id: \.self) { fps in
                        optionChip(
                            title: "\(fps) fps",
                            selected: preset.fps == fps
                        ) {
                            preset.fps = fps
                        }
                    }
                }

                optionRow(title: "画面宽度") {
                    ForEach(GIFPreset.widthOptions, id: \.self) { width in
                        optionChip(
                            title: "\(width)px",
                            selected: preset.maxWidth == width
                        ) {
                            preset.maxWidth = width
                        }
                    }
                }

                Toggle("叠入当前弹幕", isOn: $preset.includeDanmaku)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(TwinFont.small)
            }

            Divider()

            VStack(spacing: TwinSpacing.s) {
                Button {
                    onDismiss()
                    model.startGIFRecording(preset: preset)
                } label: {
                    Label("从当前画面开始录制（\(Int(preset.duration.rounded())) 秒）", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TwinTheme.bilibili)
                .controlSize(.regular)

                if let start = model.abLoop.start, let end = model.abLoop.end, end > start {
                    let span = min(end - start, GIFPreset.maxDurationLimit)
                    Button {
                        onDismiss()
                        model.startGIFRecording(preset: preset, abRange: start...end)
                    } label: {
                        Label(
                            "录制 A-B 区间（\(TwinFormat.sec2Time(Int(start)))–\(TwinFormat.sec2Time(Int(end))) · \(Int(span.rounded()))秒）",
                            systemImage: "repeat")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if model.lastGIFURL != nil {
                    Button {
                        onDismiss()
                        model.revealLastGIF()
                    } label: {
                        Label("在访达中显示最近 GIF", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .font(TwinFont.small)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(TwinSpacing.mPlus)
        .frame(width: 280)
        .onChange(of: preset) { preset.save() }
    }

    private func optionRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Text(title)
                .font(.system(size: TwinFont.Size.caption, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                content()
            }
        }
    }

    private func optionChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        TwinChip(title: title, selected: selected, accent: TwinTheme.bilibili, action: action)
    }
}
