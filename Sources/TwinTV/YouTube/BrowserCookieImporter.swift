import AppKit
import CommonCrypto
import Foundation
import Security
import SQLite3

/// 从用户的默认浏览器导入 YouTube 登录（不用任何 API、不注册客户端）：
/// 用户在自己的浏览器里正常登录 youtube.com，回到应用后点“导入”，这里读取该浏览器里 **youtube.com** 的 Cookie。
/// - Chromium 系（Chrome、Edge、Brave、Arc、Vivaldi、Chromium）：读 Cookies 数据库，用钥匙串里的
///   “<浏览器> Safe Storage” 密码解密（macOS 会弹窗询问是否允许）；
/// - Safari：读 Cookies.binarycookies（需要在“系统设置 › 隐私与安全性 › 完全磁盘访问权限”里允许双台）。
/// 只读、只在本机；得到的 Cookie 只存进钥匙串（YouTubeAccount）。
enum BrowserCookieImporter {
    struct Browser: Sendable {
        let name: String
        let bundleID: String
        /// Chromium 系：Cookies 数据库相对 ~/Library/Application Support 的路径与钥匙串服务名 / 账户名。
        let chromium: (path: String, service: String, account: String)?
    }

    static let browsers: [Browser] = [
        Browser(name: "Safari", bundleID: "com.apple.Safari", chromium: nil),
        Browser(name: "Chrome", bundleID: "com.google.Chrome",
                chromium: ("Google/Chrome/Default/Cookies", "Chrome Safe Storage", "Chrome")),
        Browser(name: "Edge", bundleID: "com.microsoft.edgemac",
                chromium: ("Microsoft Edge/Default/Cookies", "Microsoft Edge Safe Storage", "Microsoft Edge")),
        Browser(name: "Brave", bundleID: "com.brave.Browser",
                chromium: ("BraveSoftware/Brave-Browser/Default/Cookies", "Brave Safe Storage", "Brave")),
        Browser(name: "Arc", bundleID: "company.thebrowser.Browser",
                chromium: ("Arc/User Data/Default/Cookies", "Arc Safe Storage", "Arc")),
        Browser(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi",
                chromium: ("Vivaldi/Default/Cookies", "Vivaldi Safe Storage", "Vivaldi")),
        Browser(name: "Chromium", bundleID: "org.chromium.Chromium",
                chromium: ("Chromium/Default/Cookies", "Chromium Safe Storage", "Chromium")),
    ]

    /// 系统默认浏览器（不认识时退回 Safari）。
    @MainActor static var defaultBrowser: Browser {
        let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://www.youtube.com")!)
        let id = url.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
        return browsers.first { $0.bundleID == id } ?? browsers[0]
    }

    struct ImportError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// 在默认浏览器里打开 YouTube 登录页。
    @MainActor static func openSignInPage(in browser: Browser? = nil) {
        let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F")!
        if let browser, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// 读取浏览器里 youtube.com 的 Cookie。
    static func importYouTubeCookies(from browser: Browser) throws -> [String: String] {
        let cookies: [String: String]
        if let c = browser.chromium {
            cookies = try chromiumCookies(path: c.path, service: c.service, account: c.account)
        } else {
            cookies = try safariCookies()
        }
        guard cookies["SAPISID"] != nil || cookies["__Secure-3PAPISID"] != nil else {
            throw ImportError("在 \(browser.name) 里没有找到 YouTube 登录。请先在 \(browser.name) 打开 youtube.com 并登录，再回来导入。")
        }
        var result = cookies
        if result["SAPISID"] == nil { result["SAPISID"] = result["__Secure-3PAPISID"] }
        return result
    }

    private static func isYouTubeHost(_ host: String) -> Bool {
        let h = host.hasPrefix(".") ? String(host.dropFirst()) : host
        return h == "youtube.com" || h.hasSuffix(".youtube.com")
    }

    // MARK: Chromium

    private static func chromiumCookies(path: String, service: String, account: String) throws -> [String: String] {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let db = support.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: db.path) else { throw ImportError("没有找到浏览器的 Cookie 数据库。") }
        // 浏览器运行时数据库被锁住：复制一份再读。
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("twintv-cookies-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.copyItem(at: db, to: tmp)

        guard let password = keychainPassword(service: service, account: account) else {
            throw ImportError("没能读取 \(service)（需要在弹窗里点“允许”）。")
        }
        let key = deriveKey(password)

        var handle: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            throw ImportError("无法打开浏览器的 Cookie 数据库。")
        }
        defer { sqlite3_close(handle) }

        // meta.version ≥ 24 的数据库，解密后的值前面多 32 字节的域名哈希。
        var dbVersion = 0
        var meta: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT value FROM meta WHERE key='version'", -1, &meta, nil) == SQLITE_OK {
            if sqlite3_step(meta) == SQLITE_ROW, let text = sqlite3_column_text(meta, 0) { dbVersion = Int(String(cString: text)) ?? 0 }
        }
        sqlite3_finalize(meta)

        var stmt: OpaquePointer?
        let sql = "SELECT host_key, name, value, encrypted_value FROM cookies WHERE host_key LIKE '%youtube.com'"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw ImportError("读取 Cookie 失败。") }
        defer { sqlite3_finalize(stmt) }

        var result: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let hostC = sqlite3_column_text(stmt, 0), let nameC = sqlite3_column_text(stmt, 1) else { continue }
            let host = String(cString: hostC), name = String(cString: nameC)
            guard isYouTubeHost(host) else { continue }
            var value = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            if value.isEmpty, let blob = sqlite3_column_blob(stmt, 3) {
                let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 3)))
                value = decrypt(data, key: key, stripHash: dbVersion >= 24) ?? ""
            }
            if !value.isEmpty { result[name] = value }
        }
        return result
    }

    private static func keychainPassword(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    /// PBKDF2-HMAC-SHA1(password, "saltysalt", 1003 次) → 16 字节 AES 密钥（Chromium macOS 的做法）。
    private static func deriveKey(_ password: Data) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        _ = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pw.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                        s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        return key
    }

    /// “v10” + AES-128-CBC（IV 为 16 个空格，PKCS7 填充）。
    private static func decrypt(_ data: Data, key: Data, stripHash: Bool) -> String? {
        guard data.count > 3, data.prefix(3) == Data("v10".utf8) else { return nil }
        let cipher = data.dropFirst(3)
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: cipher.count + kCCBlockSizeAES128)
        var outLength = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            cipher.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                            inBytes.baseAddress, cipher.count, outBytes.baseAddress, outCapacity, &outLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        var plain = out.prefix(outLength)
        if stripHash, plain.count >= 32 { plain = plain.dropFirst(32) }
        return String(data: Data(plain), encoding: .utf8)
    }

    // MARK: Safari

    private static func safariCookies() throws -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
            "Library/Cookies/Cookies.binarycookies",
        ].map { home.appendingPathComponent($0) }
        guard let url = candidates.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }),
            let data = try? Data(contentsOf: url)
        else {
            throw ImportError("读取 Safari 的 Cookie 需要权限：请在“系统设置 › 隐私与安全性 › 完全磁盘访问权限”中允许“双台”，然后再导入。")
        }
        return parseBinaryCookies(data)
    }

    /// Safari Cookies.binarycookies：页表大端，页内与 Cookie 记录小端，字符串以 0 结尾。
    static func parseBinaryCookies(_ data: Data) -> [String: String] {
        let bytes = [UInt8](data)
        func be32(_ i: Int) -> Int { Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]) }
        func le32(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        func cString(_ i: Int) -> String {
            guard i < bytes.count else { return "" }
            var end = i
            while end < bytes.count, bytes[end] != 0 { end += 1 }
            return String(decoding: bytes[i..<end], as: UTF8.self)
        }
        guard bytes.count > 8, String(decoding: bytes[0..<4], as: UTF8.self) == "cook" else { return [:] }
        let pages = be32(4)
        var sizes: [Int] = []
        for p in 0..<pages where 8 + p * 4 + 4 <= bytes.count { sizes.append(be32(8 + p * 4)) }
        var offset = 8 + pages * 4
        var result: [String: String] = [:]
        for size in sizes {
            let page = offset
            offset += size
            guard page + 8 <= bytes.count else { break }
            let count = le32(page + 4)
            for c in 0..<count {
                let co = page + 8 + c * 4
                guard co + 4 <= bytes.count else { break }
                let cookie = page + le32(co)
                guard cookie + 32 <= bytes.count else { continue }
                let host = cString(cookie + le32(cookie + 16))
                guard isYouTubeHost(host) else { continue }
                let name = cString(cookie + le32(cookie + 20))
                let value = cString(cookie + le32(cookie + 28))
                if !name.isEmpty { result[name] = value }
            }
        }
        return result
    }
}
