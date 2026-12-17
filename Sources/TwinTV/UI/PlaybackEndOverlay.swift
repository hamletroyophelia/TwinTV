import SwiftUI

/// 播完结束页显示的“下一个”目标（可能是播放清单下一项、下一 P、合集下一集、番剧下一集或相关推荐）。
struct PlaybackNextItem: Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let coverURL: URL?
    let accent: Color
}

/// 统一的播完结束浮层（B 站视频、番剧、YouTube 共用）：
/// - 「清单与推荐 / 仅清单与分集」模式且存在下一项时，自动 5 秒倒计时并可点击立即播放或取消；
/// - 「播完暂停」模式或无下一项时停在结束页，提供「重播」与「下一个」按钮；
/// - 底部可直接切换 4 种播放方式。
struct PlaybackEndOverlay: View {
    let next: PlaybackNextItem?
    let accent: Color
    var onClose: (() -> Void)? = nil
    /// 用户已经离开过这次结束页。展开后不再从头倒计时。
    var holdsAutoplay = false
    var backHelp = "返回（Esc）"
    let onReplay: () -> Void
    let onPlayNext: () -> Void

    @AppStorage(AppSettings.Key.playerStrategy) private var strategyRaw = PlayStrategy.recommend.rawValue
    @State private var countdown: Int?
    @State private var cancelled = false

    private var strategy: PlayStrategy { PlayStrategy(rawValue: strategyRaw) ?? .recommend }
    private var shouldCountdown: Bool {
        !cancelled && ShellLogic.endScreenCountsDown(
            autoAdvances: strategy.autoAdvances, hasNext: next != nil, held: holdsAutoplay)
    }

    var body: some View {
        ZStack {
            TwinTheme.scrimStrong
            VStack(spacing: TwinSpacing.mPlus) {
                HStack(spacing: TwinSpacing.xl) {
                    Button {
                        countdown = nil
                        onReplay()
                    } label: {
                        VStack(spacing: TwinSpacing.s) {
                            Image(systemName: "arrow.counterclockwise").font(.system(size: 24, weight: .semibold))
                            Text("重播").font(.system(size: TwinFont.Size.small, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .frame(width: 84, height: 84)
                        .background(TwinTheme.playerFill, in: RoundedRectangle(cornerRadius: TwinRadius.player, style: .continuous))
                    }
                    .buttonStyle(.twinPress)

                    if let next {
                        Button {
                            countdown = nil
                            onPlayNext()
                        } label: {
                            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                                ZStack(alignment: .bottomLeading) {
                                    RemoteImage(url: next.coverURL, width: 320)
                                        .frame(width: 200, height: 112)
                                        .clipped()
                                        .background(TwinTheme.playerFill)
                                        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                                    if let countdown {
                                        Text("\(countdown) 秒后播放")
                                            .font(.system(size: TwinFont.Size.meta, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, TwinSpacing.s)
                                            .frame(height: 22)
                                            .twinCapsule(.filled(next.accent))
                                            .padding(TwinSpacing.s)
                                    }
                                }
                                .frame(width: 200, height: 112)
                                Text(next.subtitle)
                                    .font(TwinFont.caption)
                                    .foregroundStyle(TwinTheme.playerTertiaryText)
                                Text(next.title)
                                    .font(.system(size: TwinFont.Size.small, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(width: 200, alignment: .leading)
                            }
                        }
                        .buttonStyle(.twinPress)
                    }
                }

                HStack(spacing: TwinSpacing.m) {
                    if countdown != nil {
                        Button("取消自动播放") {
                            cancelled = true
                            countdown = nil
                        }
                        .buttonStyle(.twinPress)
                        .font(TwinFont.label)
                        .foregroundStyle(.white)
                        .padding(.horizontal, TwinSpacing.m)
                        .frame(height: 28)
                        .twinCapsule(.onMedia)
                    }

                    Menu {
                        ForEach(PlayStrategy.allCases) { mode in
                            Button {
                                strategyRaw = mode.rawValue
                                if mode == .loop {
                                    countdown = nil
                                    onReplay()
                                }
                            } label: {
                                Label(mode.title, systemImage: mode == strategy ? "checkmark" : mode.symbol)
                            }
                        }
                    } label: {
                        HStack(spacing: TwinSpacing.xs) {
                            Image(systemName: strategy.symbol).font(.system(size: TwinFont.Size.caption, weight: .medium))
                            Text("播完：\(strategy.shortTitle)").font(TwinFont.label)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, TwinSpacing.m)
                        .frame(height: 28)
                        .twinCapsule(.onMedia)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, TwinSpacing.l)
            .padding(.vertical, TwinSpacing.l)
        }
        .overlay(alignment: .topLeading) {
            if let onClose {
                TwinIconButton.onMedia(systemImage: "chevron.left", help: backHelp) {
                    countdown = nil
                    onClose()
                }
                .padding(.horizontal, TwinSpacing.xs)
                .frame(height: 36)
                .playerGlass(in: Capsule(), interactive: true, tint: TwinTheme.playerGlassTint)
                .padding(.top, TwinSpacing.mPlus)
                .padding(.leading, TwinSpacing.mPlus)
            }
        }
        .environment(\.colorScheme, .dark)
        .task(id: "\(next?.id ?? "")|\(strategyRaw)|\(cancelled)|\(holdsAutoplay)") {
            guard shouldCountdown else {
                countdown = nil
                return
            }
            for remaining in stride(from: 5, through: 1, by: -1) {
                countdown = remaining
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, !cancelled else {
                    countdown = nil
                    return
                }
            }
            countdown = nil
            onPlayNext()
        }
    }
}

/// 播放器控制条上的播完方式快捷菜单（B 站与 YouTube 控制条共用）。
struct PlayStrategyButton: View {
    var accent: Color = TwinTheme.bilibili
    @AppStorage(AppSettings.Key.playerStrategy) private var strategyRaw = PlayStrategy.recommend.rawValue

    private var strategy: PlayStrategy { PlayStrategy(rawValue: strategyRaw) ?? .recommend }
    private var emphasized: Bool { strategy == .loop || strategy == .pause }

    var body: some View {
        Menu {
            ForEach(PlayStrategy.allCases) { mode in
                Button {
                    strategyRaw = mode.rawValue
                } label: {
                    Label(mode.title, systemImage: mode == strategy ? "checkmark" : mode.symbol)
                }
            }
        } label: {
            Image(systemName: strategy.symbol)
                .font(.system(size: TwinFont.Size.lead, weight: .medium))
                .foregroundStyle(emphasized ? Color.white : TwinTheme.playerSecondaryText)
                .frame(width: 30, height: 30)
                .onMediaHoverDisc(visible: !emphasized)
                .onMediaAccentCircle(active: emphasized, accent: accent)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .twinIconLabel("播完方式：\(strategy.title)")
    }
}
