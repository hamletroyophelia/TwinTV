<p align="center"><img src="Support/Icon/AppIcon-1024.png" alt="" width="104"></p>
<h1 align="center">双台 TwinTV</h1>
<p align="center">在 Mac 上浏览哔哩哔哩和 YouTube，用一份播放清单接着看。</p>
<p align="center">
  <a href="https://github.com/hamletroyophelia/TwinTV/releases/latest">下载正式版</a> ·
  <a href="#安装与升级">安装与升级</a> ·
  <a href="#youtube">YouTube 配置</a> ·
  <a href="PRIVACY.md">隐私与使用条款</a> ·
  <a href="https://github.com/hamletroyophelia/TwinTV/issues">反馈问题</a>
</p>

**Apple 芯片 · macOS 15 及以上 · 手动更新**。TwinTV 是基于 [wiliwili](https://github.com/xfangfang/wiliwili) 移植和重写的独立开源客户端，与哔哩哔哩、YouTube 及 Google 没有官方隶属关系。

> [下载 TwinTV 1.0.1 的 DMG](https://github.com/hamletroyophelia/TwinTV/releases/download/v1.0.1/TwinTV-1.0.1-arm64.dmg) · [SHA-256 校验文件](https://github.com/hamletroyophelia/TwinTV/releases/download/v1.0.1/SHA256SUMS.txt) · [发行说明](https://github.com/hamletroyophelia/TwinTV/releases/tag/v1.0.1)
>
> 安装包使用临时签名（ad hoc），没有 Apple Developer ID 身份认证，**未经 Apple 公证**。首次打开可能受系统限制。

![TwinTV 里的 YouTube 公开频道与双平台侧栏](docs/screenshots/channels.png)

## 开始使用

1. 首次启动时可只用哔哩哔哩，或阅读条款后启用双平台。之后可在“设置 → 通用”换成单个平台，或恢复双平台。
2. 按 **⌘F** 搜索，或按 **⌘O** 粘贴视频链接。支持 BV、番剧 ss / ep、哔哩哔哩直播间、b23.tv 分享短链接以及 YouTube 视频链接。分 P 和链接里的起始时间优先于本机续播位置。
3. 右键点视频卡片加入播放清单，或选“下一个播放”。在创作者的播单里点“播放全部”后，离开页面也能继续载入后续条目。暂时关掉某个平台时，清单会跳过对应内容，保留原有顺序。

| 场景 | 哔哩哔哩 | YouTube |
| --- | --- | --- |
| 浏览 | 首页推荐、热门、番剧、影视、直播、UP 主空间与播单 | 公开频道、本机关注、媒体库。配置数据接口后可使用全站视频搜索、频道播单与评论 |
| 账号 | 在“我的”扫码登录，查看动态、收藏、历史和互动通知 | 可选 Google 只读授权，用于查看订阅和喜欢的视频 |
| 播放 | 原生 AVPlayer，支持多 P、选集、字幕、弹幕、音轨和画质选择 | 可见的官方嵌入播放器。字幕、画质和广告由 YouTube 提供 |
| 续播 | 按本机身份和分 P / 分集保存。可设置是否上报进度 | 按本机访客或 Google 频道保存。手机和 Mac 之间的进度不保证同步 |
| 音乐与离线 | 听歌模式、歌词、点播视频与番剧下载、断点恢复和本机选集 | 在音乐页选择视频后打开官方播放器。没有音频提取、下载或后台播放 |

玻璃材质适用于 macOS 26 及以上。早期系统使用替代材质。HDR、杜比、高码率、VideoToolbox 增强、Anime4K 和本地字幕翻译取决于片源、账号权限、系统、硬件及语言包。直播需要可用的 HLS 线路。请只下载或分享获准使用的内容。

<details>
<summary>查看哔哩哔哩首页与 YouTube 频道页</summary>

![哔哩哔哩首页](docs/screenshots/bilibili.png)

![YouTube 公开频道页](docs/screenshots/channel.png)

以上界面使用访客内容和公开频道，开启了“降低透明度”。实际推荐、封面与可用内容会变化。

</details>

## 安装与升级

1. 在同一个 [GitHub Release](https://github.com/hamletroyophelia/TwinTV/releases/latest) 下载 `.dmg` 和 `SHA256SUMS.txt`，放进同一文件夹。在该文件夹打开终端并运行以下命令。

   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   ```

2. 核实文件来源，确认对应镜像显示 `OK`。退出原来的 TwinTV，打开镜像，把 TwinTV 拖入 Applications（应用程序），推出镜像后再启动。
3. 如果 macOS 仅提示无法验证开发者或未经公证，确认信任来源并已完成校验后，按 [Apple 的操作说明](https://support.apple.com/zh-cn/102445) 到“系统设置 → 隐私与安全性”，为 TwinTV 选择“仍要打开”。受管理的设备可能没有此选项。遇到恶意软件、已损坏或校验失败提示，请停止安装。不要关闭系统安全保护。

**从旧版升级**时可先备份旧的应用，再替换应用本身。请保留原来的钥匙串、偏好设置、下载目录和应用支持目录。签名变化可能让 macOS 再次要求钥匙串授权。拒绝后可在账号设置里重试或重新登录。

旧版 YouTube 浏览器会话不会迁移。旧观看列表和进度没有区分账号，在“设置 → 账号”中可选择导入到当前身份，已有位置优先。导入只执行一次，旧版原件可另行删除。旧版登录信息也有单独的清理入口。

## YouTube

**直接使用**。不需要 API 密钥或 Google 登录。可以查看内置公开频道近期内容、搜索公开频道和本机关注的视频、添加频道、粘贴视频链接，在本机保存关注、收藏、稍后看和观看记录。可添加含频道 ID 的 `youtube.com/channel/UC…` 链接。频道源可能限流，刷新可重试。

**启用全站视频搜索和公开数据**。在 [Google Cloud 控制台](https://console.cloud.google.com/) 选择自己的项目并启用 [YouTube Data API v3](https://developers.google.com/youtube/v3/getting-started)。创建 API 密钥，并将 API 使用范围限制在 YouTube Data API v3。在“设置 → 账号 → 配置公开数据密钥”保存。搜索、播单、评论和可用的直播聊天会消耗对应项目的配额。

**读取自己的订阅与喜欢的视频**。在启用了 YouTube Data API v3 的项目里配置 OAuth 同意屏幕和桌面应用客户端。测试状态下请将自己的账号加入测试用户。下载桌面客户端 JSON，在“设置 → 账号”点击“选择桌面客户端 JSON 并连接…”，在系统浏览器里授权。应用只请求 `youtube.readonly`，通过本机回环地址接收结果。详见 [Google 桌面应用授权指南](https://developers.google.com/identity/protocols/oauth2/native-app)。可以直接使用此授权访问数据接口，无需另填 API 密钥。

Google 数据授权与播放器登录相互独立。应用不会读取浏览器的 Cookie。订阅变更等写入操作请在官网完成。遇到禁止嵌入或要求平台登录的视频，可手动选择在 YouTube 打开。[官方接口对观看历史及稍后观看的访问有限制](https://developers.google.com/youtube/v3/docs/playlistItems/list)。TwinTV 的本机媒体库和续播位置不会写入 YouTube 账号。

![深色外观下的账号设置](docs/screenshots/accounts.png)

## 常用快捷键

| 操作 | 默认快捷键 |
| --- | --- |
| 命令面板、搜索、打开链接 | ⌘K、⌘F、⌘O |
| 展开或收起侧栏 | ⌃⌘S |
| 哔哩哔哩首页、动态、我的 | ⌘1、⌘2、⌘3 |
| YouTube 首页、订阅、媒体库 | ⌘4、⌘5、⌘6 |
| 音乐、播放清单、下载 | ⌘7、⌘L、⌘J |
| 播放或暂停、后退、前进、全屏 | 空格、←、→、F |
| 应用内小窗、画中画或独立悬浮窗 | ⇧⌘I、⇧⌘P |
| 记录时间点书签 | ⌘B |
| 哔哩哔哩弹幕、截图、片段循环、音乐模式 | D、⇧⌘S、⇧⌘L、⇧⌘M |

可在“设置 → 操作与快捷键”修改部分按键和鼠标动作。支持的操作随播放类型变化，具体见“播放”菜单。

## 数据与反馈

- 凭据保存到 macOS 钥匙串。播放位置、搜索、媒体库与偏好按本机身份管理。混合播放清单、书签、下载及部分设置由同一 macOS 用户共用。数据文件位于 `~/Library/Application Support/com.wiliwili.mac/`，下载位置可以修改。
- 哔哩哔哩空降助手使用 [Re:BilibiliSponsorBlock 社区节点](https://github.com/BilibiliSponsorBlock/server_list)与本机弹幕、评论识别。歌词匹配会请求相应服务。详细说明和清理方法见[隐私说明与使用条款](PRIVACY.md)。
- [反馈问题](https://github.com/hamletroyophelia/TwinTV/issues)时请提供应用版本、系统版本、芯片型号、公开的复现步骤、预期与实际结果。请勿公开密钥、OAuth JSON、Cookie、私人链接或带有账号信息的截图。

## 从源码构建

需要 Apple 芯片 Mac、完整 Xcode 和 Swift 6 工具链。建议使用含 macOS 26 或更新 SDK 的 Xcode。本版在 Swift 6.4.4、macOS SDK 27.3 上构建，部署目标为 macOS 15。项目使用 Swift Package Manager，没有外部 Swift 包依赖。

```sh
git clone https://github.com/hamletroyophelia/TwinTV.git
cd TwinTV
git checkout v1.0.1
./build.sh test
./build.sh run
```

| 命令 | 作用 |
| --- | --- |
| `./build.sh` | 构建 `build/TwinTV.app`。已有开发包时沿用签名，也可指定 `SIGN_IDENTITY` |
| `./build.sh test` | 运行测试，支持追加 `--filter` |
| `./build.sh dmg` | 在独立的 `build/release/` 目录生成临时签名应用、镜像和校验文件 |
| `build/TwinTV.app/Contents/MacOS/TwinTV --verify-installation` | 在启动账号和网络服务前检查打包资源 |

如安装了多个 Xcode，可用 `DEVELOPER_DIR` 指定工具链。直接执行 `swift run` 或测试时，应用与正式包使用不同的数据目录，且不会读取正式应用的钥匙串。

## 许可与致谢

按 [GPL-3.0](LICENSE) 发布。感谢 [wiliwili](https://github.com/xfangfang/wiliwili)、[Anime4K](https://github.com/bloc97/Anime4K) 和图标项目。组件来源与许可见[第三方说明](THIRD_PARTY.md)。平台名称、商标及视频内容归各自权利人所有。
