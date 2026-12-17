# 双台 TwinTV

macOS 原生的哔哩哔哩 + YouTube 客户端（SwiftUI + AppKit + AVPlayer）。由 [wiliwili](https://github.com/xfangfang/wiliwili) 移植重写，非官方项目。

![直播间](docs/screenshots/live-room.jpg)

## 功能

**哔哩哔哩**
- 推荐 / 热门 / 追番 / 影视 / 动态 / 我的；搜索支持排序与时长筛选
- 视频页：简介卡片、数据卡片、标签、相关推荐、UP 主投稿；UP 主空间（关注、排序、投稿内搜索）
- 直播：分区与排序筛选、聊天室式弹幕（头像、大航海徽标、新消息提示）、同游戏 / 同分区直播与主播视频推荐、刷新回到最新
- 画质：8K / 4K / HDR / 杜比视界、Hi-Res 无损与杜比全景声音轨；“自动”选最高画质与码率；控制条与设置共用一份偏好
- 弹幕（屏蔽词 / 正则、合并重复）、CC 字幕（可用系统离线翻译生成译文与双语字幕）、断点续播
- 空降助手（BilibiliSponsorBlock 社区数据）自动跳过推广片段，可撤销
- AI 视频总结（B 站官方）、视频分段、高能进度条、悬停预览缩略图、仅音频播放
- 推荐流过滤：短视频、短剧 / AI 短剧、关键词、屏蔽 UP 主

**YouTube**
- 官方嵌入播放器 + Innertube WEB 接口：首页、订阅、媒体库、分类、直播、搜索筛选

**播放器**
- 固定尺寸、可拖动的浮动控制条；全屏窗口；画中画（可自动隐藏 App）
- 截图（PNG / JPEG、可含弹幕、缩略图预览）
- 鼠标操作（单击、双击、长按、滚轮、中键、侧键，默认全部为“无”）与快捷键自定义
- 倍速菜单（含自定义倍速）、按住 → 临时加速
- AI 超分 / AI 插帧（macOS 26 系统 VideoToolbox 模型；1080p 以下片源超分）
- Anime4K 动画增强：把 Anime4K（MIT）的 mpv 着色器在运行时翻译成 Metal，模式 A / B / C，线条修复 + 2 倍放大，可只对番剧和动画区启用
- 自绘 HDR / 杜比视界：AVFoundation 解码，Metal 做 BT.2390 色调映射到屏幕能力（参考 IINA / mpv），EDR 输出

![直播首页](docs/screenshots/live-home.jpg)

## 构建

需要 macOS 15+、Xcode 16+（Swift 6）。

```bash
./build.sh        # 生成 build/TwinTV.app 并签名
./build.sh run    # 生成后启动
```

签名：钥匙串里有 “Apple Development” 或 “Developer ID Application” 证书时自动使用，否则用临时签名。

## 发布到 GitHub（让别人能直接打开）

1. 用 **Developer ID Application** 证书签名（需要付费开发者账号），开启 Hardened Runtime。
2. 公证：`xcrun notarytool submit TwinTV.zip --keychain-profile <配置名> --wait`，然后 `xcrun stapler staple build/TwinTV.app`。
3. 打包：`ditto -c -k --keepParent build/TwinTV.app TwinTV.zip`（或做成 DMG），在 GitHub Releases 上传。

没有开发者账号时只能发未公证版本，别人首次打开需在“系统设置 › 隐私与安全性”里点“仍要打开”。

## 隐私与原则

- 登录 Cookie 只存钥匙串；不伪造浏览器指纹参数、不冒充 YouTube 客户端、不伪造 PO Token。
- 不使用 PCDN 线路。

## 致谢与许可

- 原项目：wiliwili（GPL-3.0）
- 图标：Material Symbols、Material Design Icons（Apache 2.0）、Lucide（ISC），见 `Support/Icons/LICENSES.md`。
- Anime4K 着色器：bloc97/Anime4K（MIT），见 `Support/Anime4K/LICENSE`。杜比图标仅用于标示格式，非官方商标。
- 空降助手数据：BilibiliSponsorBlock（bsbsb.top）。
- 与哔哩哔哩、Google / YouTube、杜比实验室无关。
