import SwiftUI

/// 视频卡片，布局照 wiliwili `resources/xml/views/video_card.xml`：
/// 上方圆角封面，底部渐变条左侧播放数与弹幕数、右侧时长；
/// 下方两行标题，再下一行是黄色推荐理由标签或“UP 图标 + UP 主·时间”。
/// B 站与 YouTube 的卡片都用它。
struct VideoCardView: View, Equatable {
    let item: VideoCardItem
    @Environment(\.displayScale) private var scale
    @State private var hovering = false
    /// 封面这次加载结束（成功或失败）。之前在灰色占位上就叠深色渐变和白字，加载慢时整屏是脏灰块。
    @State private var coverFinished = false

    /// 内存缓存已命中的卡片首帧即就绪，无需挂载微光动画或再做一次淡入状态切换。
    private var isCoverReady: Bool {
        if coverFinished { return true }
        guard let url = item.cover else { return true }
        return ImagePipeline.shared.cached(url, pixelWidth: Int(340 * scale)) != nil
    }

    /// 内容没变就不重算：推荐流追加一页时，已经在屏幕上的卡片不再重新求值。
    nonisolated static func == (a: VideoCardView, b: VideoCardView) -> Bool { a.item == b.item }

    private var youtube: Bool {
        if case .youtube = item.target { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(TwinFont.cardTitle)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(hovering ? (youtube ? TwinTheme.youtubeText : TwinTheme.bilibiliText) : .primary)
                footer
            }
            .frame(minHeight: 2.5 * TwinFont.Size.cardTitle + 25, alignment: .topLeading)
            .padding(.horizontal, 3)
            .padding(.top, 9)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(TwinMotion.hover, value: hovering)
    }

    private var cover: some View {
        coverPlaceholder
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                RemoteImage(url: item.cover, width: 340, finished: $coverFinished)
                    .scaleEffect(hovering && !TwinMotion.reduced ? 1.04 : 1)
            }
            // 播放数、时长随封面一起出现；加载失败时也显示（此时压在灰底上，仍有渐变保证可读）。
            .overlay(alignment: .bottom) {
                if isCoverReady, !item.viewCount.isEmpty || !item.danmakuCount.isEmpty || !item.rightBottomBadge.isEmpty {
                    statsBar.transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let mark = item.promotionMark {
                    RemoteImage(url: mark, contentMode: .fit, width: 64)
                        .frame(height: 16)
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous)
                    .stroke(TwinTheme.hairline, lineWidth: 0.5)
            )
            // 阴影只在悬停的那一张上画；整屏卡片常驻阴影会让滚动时每帧多一遍离屏渲染。
            .twinShadow(.card, active: hovering)
            .offset(y: hovering && !TwinMotion.reduced ? -2 : 0)
    }

    /// 封面加载中是与骨架屏一样的微光；加载结束后是静止的灰底（失败时留着）。
    @ViewBuilder private var coverPlaceholder: some View {
        if isCoverReady {
            TwinTheme.placeholder
        } else {
            TwinTheme.placeholder.twinShimmer()
        }
    }

    private var statsBar: some View {
        HStack(spacing: TwinSpacing.xs) {
            if !item.viewCount.isEmpty {
                TwinIcon(name: "widget-video-play-count", fallback: "play.rectangle", size: 14)
                Text(item.viewCount)
            }
            if !item.danmakuCount.isEmpty {
                TwinIcon(name: "widget-video-danmaku", fallback: "text.bubble", size: 14)
                    .padding(.leading, 6)
                Text(item.danmakuCount)
            }
            Spacer(minLength: 4)
            if !item.rightBottomBadge.isEmpty {
                Text(item.rightBottomBadge)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(TwinTheme.scrimLight, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
            }
        }
        .font(TwinFont.stat)
        .foregroundStyle(.white)
        .padding(.horizontal, TwinSpacing.s)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .background(LinearGradient(colors: [.clear, TwinTheme.scrim], startPoint: .top, endPoint: .bottom))
    }

    private var footer: some View {
        HStack(spacing: 5) {
            if !item.reason.isEmpty {
                Text(item.reason)
                    .font(.system(size: TwinFont.Size.caption, weight: .medium))
                    .foregroundStyle(TwinTheme.fontYellow1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(TwinTheme.yellow1, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
                    .fixedSize()
            } else if youtube, !item.author.isEmpty {
                Image(systemName: "play.rectangle").font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
            } else if !item.author.isEmpty {
                TwinIcon(name: "widget-up", fallback: "person.crop.square", size: 13)
                    .foregroundStyle(TwinTheme.fontGrey)
            }
            Text(item.author)
                .font(TwinFont.meta)
                .foregroundStyle(TwinTheme.fontGrey)
                .lineLimit(1)
        }
        .frame(height: 18)
    }
}
