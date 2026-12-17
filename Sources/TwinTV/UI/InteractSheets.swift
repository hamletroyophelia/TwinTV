import SwiftUI

/// 投币对话框，照 wiliwili `player_coin.xml`：选择 1 或 2 枚，可同时点赞。
struct CoinSheet: View {
    let left: Int
    let onConfirm: (Int, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var count = 1
    @State private var alsoLike = true

    var body: some View {
        VStack(spacing: TwinSpacing.l) {
            Text(tr("wiliwili/player/coin/title")).font(.headline)
            Text(tr("wiliwili/player/coin/hint")).foregroundStyle(TwinTheme.fontGrey)
            Picker("", selection: $count) {
                ForEach(1...max(1, min(2, left)), id: \.self) { Text("\($0) 枚").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 180)
            Toggle(tr("wiliwili/player/coin/like"), isOn: $alsoLike)
            HStack {
                Button("取消") { dismiss() }
                Button("确定") {
                    onConfirm(count, alsoLike)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(TwinSpacing.xl)
        .frame(width: 300)
        .onAppear { count = min(2, left) }
    }
}

/// 收藏对话框，照 wiliwili `player_collection.xml`：列出自己的收藏夹并勾选当前归属，确认后一次提交差异。
struct FavoriteSheet: View {
    let aid: UInt64
    let onConfirm: ([UInt64], [UInt64]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [FolderWithState] = []
    @State private var checked: Set<UInt64> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.m) {
            Text(tr("wiliwili/player/collection/title")).font(.headline)
            if let error { Text(error).foregroundStyle(TwinTheme.fontGrey) }
            ScrollView {
                VStack(alignment: .leading, spacing: TwinSpacing.s) {
                    ForEach(folders) { f in
                        Toggle(isOn: Binding(
                            get: { checked.contains(f.id) },
                            set: { if $0 { checked.insert(f.id) } else { checked.remove(f.id) } })
                        ) {
                            Text("\(f.title)  ").font(TwinFont.body)
                                + Text("\(f.mediaCount)").font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey)
                        }
                    }
                }
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("确定") {
                    let original = Set(folders.filter(\.favState).map(\.id))
                    onConfirm(Array(checked.subtracting(original)), Array(original.subtracting(checked)))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(TwinSpacing.xl)
        .frame(width: 340)
        .task {
            do {
                folders = try await BiliAPI.getFoldersWithState(aid: aid)
                checked = Set(folders.filter(\.favState).map(\.id))
            } catch {
                self.error = (error as? BiliError)?.message ?? error.localizedDescription
            }
        }
    }
}
