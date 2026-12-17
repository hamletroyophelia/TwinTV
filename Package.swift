// swift-tools-version: 6.0

// TwinTV（双台）：wiliwili 的 macOS 原生重构版。
// 界面、页面与功能照着 wiliwili 做；接口层与 presenter 逻辑从 wiliwili 的 C++ 源码移植为 Swift，
// 网络走 URLSession，播放走 AVPlayer。整体按 wiliwili 的 GPL-3.0 发布。

import PackageDescription

let package = Package(
    name: "TwinTV",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "TwinTV",
            path: "Sources/TwinTV",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "TwinTVTests",
            dependencies: ["TwinTV"],
            path: "Tests/TwinTVTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
