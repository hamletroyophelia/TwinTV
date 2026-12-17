import SwiftUI

/// 直播页右侧的聊天室式弹幕列表：首字头像、用户名、气泡消息，大航海成员带徽标。
/// 跟随最新消息滚动；向上翻看时暂停跟随，底部出现“N 条新消息”按钮回到最新。
struct LiveChatPanel: View {
    let messages: [LiveDanmakuMessage]
    var title = "直播弹幕"
    var accent = TwinTheme.bilibili
    var emptyText = "等待弹幕…"
    /// 内嵌在别的侧栏里（YouTube 播放页的分页）时不画自己的标题行。
    var showsHeader = true

    @State private var following = true
    @State private var unread = 0
    /// 只在用户自己滚动时更新“是否跟随”；新消息撑大内容时的几何变化不算。
    @State private var userScrolling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                        ForEach(messages) {
                            LiveChatRow(message: $0, accent: accent)
                                .id($0.id)
                                .transition(.asymmetric(
                                    insertion: .twinPlayerNotice, removal: .opacity))
                        }
                    }
                    .animation(TwinMotion.chat, value: messages.last?.id)
                    .padding(.horizontal, TwinSpacing.m)
                    .padding(.vertical, TwinSpacing.sPlus)
                }
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 24
                } action: { _, atBottom in
                    if atBottom {
                        following = true
                        unread = 0
                    } else if userScrolling {
                        following = false
                    }
                }
                .onScrollPhaseChange { _, phase in
                    userScrolling = phase == .interacting || phase == .decelerating
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: messages.last?.id) {
                    guard let last = messages.last?.id else { return }
                    if following {
                        withAnimation(TwinMotion.chat) { proxy.scrollTo(last, anchor: .bottom) }
                    } else {
                        unread += 1
                    }
                }
                .overlay(alignment: .bottom) {
                    if !following, unread > 0 {
                        Button {
                            if let last = messages.last?.id {
                                withAnimation(TwinMotion.chat) { proxy.scrollTo(last, anchor: .bottom) }
                            }
                            following = true
                            unread = 0
                        } label: {
                            Label("\(min(unread, 99))\(unread > 99 ? "+" : "") 条新消息", systemImage: "arrow.down")
                                .font(.system(size: TwinFont.Size.meta, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, TwinSpacing.m)
                                .frame(height: 26)
                                .twinCapsule(.filled(accent))
                                .twinShadow(.floating)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, TwinSpacing.sPlus)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .overlay {
                    if messages.isEmpty {
                        VStack(spacing: TwinSpacing.s) {
                            OpenIcon(name: "lucide-message-circle", size: 26, fallback: "bubble.left.and.bubble.right")
                                .foregroundStyle(TwinTheme.fontGrey)
                            Text(emptyText).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                        }
                    }
                }
                .animation(TwinMotion.quick, value: following)
            }
        }
        .background(TwinTheme.grey1.opacity(0.55), in: RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: TwinSpacing.s) {
            OpenIcon(name: "lucide-message-square-text", size: 16, fallback: "text.bubble")
                .foregroundStyle(accent)
            Text(title).font(TwinFont.sectionTitle)
            Spacer()
        }
        .padding(.horizontal, TwinSpacing.mPlus)
        .padding(.vertical, TwinSpacing.sPlus)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }
}

private struct LiveChatRow: View {
    let message: LiveDanmakuMessage
    let accent: Color

    var body: some View {
        HStack(alignment: .top, spacing: TwinSpacing.s) {
            avatar
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if !message.badge.isEmpty {
                        Text(message.badge)
                            .font(.system(size: TwinFont.Size.tiny, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .twinCapsule(.filled(Self.color(argb: message.badgeColor, fallback: accent)))
                    }
                    if let badge = guardBadge {
                        Text(badge.title)
                            .font(.system(size: TwinFont.Size.tiny, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .twinCapsule(.filled(badge.color))
                    }
                    Text(message.user)
                        .font(.system(size: TwinFont.Size.meta, weight: .medium))
                        .foregroundStyle(message.guardLevel > 0 || !message.badge.isEmpty ? accent : TwinTheme.fontGrey)
                        .lineLimit(1)
                }
                if !message.text.isEmpty {
                Text(message.text)
                    .font(TwinFont.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, TwinSpacing.sPlus)
                    .padding(.vertical, 6)
                    .background(
                        TwinTheme.background,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 3, bottomLeadingRadius: 12, bottomTrailingRadius: 12,
                            topTrailingRadius: 12, style: .continuous))
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 3, bottomLeadingRadius: 12, bottomTrailingRadius: 12,
                            topTrailingRadius: 12, style: .continuous
                        )
                        .strokeBorder(
                            message.guardLevel > 0 || message.badgeColor != 0
                                ? Self.color(argb: message.badgeColor, fallback: accent).opacity(0.4) : .clear))
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// 没有头像接口时用名字首字 + 由名字决定的柔和底色。
    private var avatar: some View {
        let hue = Double(abs(message.user.hashValue % 360)) / 360
        return Text(String(message.user.prefix(1)))
            .font(.system(size: TwinFont.Size.small, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color(hue: hue, saturation: 0.35, brightness: 0.82), in: Circle())
            .overlay {
                if !message.face.isEmpty {
                    RemoteImage(
                        url: message.face.contains("hdslb.com")
                            ? BiliImage.url(message.face, BiliImage.faceExt) : URL(string: message.face),
                        width: 52)
                        .frame(width: 26, height: 26)
                        .clipShape(Circle())
                }
            }
    }

    static func color(argb: Int, fallback: Color) -> Color {
        guard argb != 0 else { return fallback }
        return Color(
            red: Double((argb >> 16) & 0xFF) / 255, green: Double((argb >> 8) & 0xFF) / 255,
            blue: Double(argb & 0xFF) / 255)
    }

    private var guardBadge: (title: String, color: Color)? {
        switch message.guardLevel {
        case 1: ("总督", Color(red: 0.86, green: 0.28, blue: 0.24))
        case 2: ("提督", Color(red: 0.62, green: 0.38, blue: 0.9))
        case 3: ("舰长", Color(red: 0.25, green: 0.55, blue: 0.95))
        default: nil
        }
    }
}
