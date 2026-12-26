# TwinTV 第三方声明

TwinTV 是社区开发的 macOS 客户端，与哔哩哔哩、YouTube、Google 或 Apple 没有官方合作或从属关系。平台商标和网络内容归各自权利人所有。项目的自由软件许可仅适用于由项目分发且可按该许可使用的代码和资源。

| 来源 | 使用范围 | 许可文件 |
| --- | --- | --- |
| [xfangfang/wiliwili](https://github.com/xfangfang/wiliwili) | 将部分 C++ 接口、数据模型与页面逻辑移植到 Swift，复用本地化文案及部分界面图标 | [GPL-3.0](Support/wiliwili/LICENSE) |
| [bloc97/Anime4K](https://github.com/bloc97/Anime4K) | `Support/Anime4K` 中的 GLSL 着色器，保留作者声明，运行时转换为 Metal | [MIT](Support/Anime4K/LICENSE) |
| [Google Material Symbols](https://github.com/google/material-design-icons)、[Pictogrammers](https://github.com/Templarian/MaterialDesign)、[Lucide](https://github.com/lucide-icons/lucide) 与 Feather | `Support/Icons` 中的 SVG | [图标说明及完整许可证](Support/Icons/LICENSES.md) |

应用图标由 `Support/Icon/make_icon.swift` 绘制。系统字体、SF Symbols 和系统媒体框架由 macOS 提供。YouTube 播放器由 YouTube 在线加载。应用不分发影片、音乐、歌词、用户导入的字体或第三方账号凭据。

应用包内的许可文本位于 `Contents/Resources/Licenses`、`Contents/Resources/icons/Licenses` 和 `Contents/Resources/anime4k`。对应源码与构建脚本见 [TwinTV 仓库](https://github.com/hamletroyophelia/TwinTV) 中和安装包同名版本的标签。
