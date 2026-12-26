import Foundation

/// Offline diagnostics for a copied application, before account restoration or window creation.
/// Signature verification belongs to codesign. Here we exercise the app's actual resource loaders.
enum InstallationCheck {
    static func run() -> Never {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let root = Bundle.main.resourceURL,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            fail("请在打包后的 TwinTV.app 中执行检查。")
        }
        for name in ["AppIcon.icns", "Licenses/GPL-3.0.txt", "Licenses/THIRD_PARTY.md",
                     "icons/LICENSES.md", "icons/Licenses/Apache.txt", "icons/Licenses/Lucide.txt",
                     "icons/Licenses/Pictogrammers.txt", "anime4k/LICENSE", "svg/widget-up.svg"] {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(name)), !data.isEmpty else {
                fail("无法读取 \(name)")
            }
        }
        guard TwinPrivacy.document != nil else { fail("无法读取隐私说明。") }
        let key = "wiliwili/home/rcmd/tab"
        guard tr(key) != key, !tr(key).isEmpty else { fail("无法加载界面文案。") }
        let chains = Anime4K.Mode.allCases.flatMap { mode in
            [true, false].flatMap { Anime4K.chain(mode: mode, highQuality: $0) }
        }
        for file in Set(chains.map(\.file)).sorted() {
            guard let source = Anime4K.source(named: file), !Anime4K.parse(source).isEmpty else {
                fail("无法加载 \(file)")
            }
        }
        print("TwinTV \(version) (\(build)) · 应用资源检查通过")
        exit(EXIT_SUCCESS)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("TwinTV · \(message)\n".utf8))
        exit(EXIT_FAILURE)
    }
}
