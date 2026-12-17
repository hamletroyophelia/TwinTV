import Foundation
import Security

/// 登录 Cookie 只存在钥匙串里（不写 UserDefaults、不写文件、不打日志）。
/// wiliwili 原版写在配置文件 `wiliwili_config.json` 里；原生版改用钥匙串。
/// B 站与 YouTube 各用一个条目（account 不同）。
enum Keychain {
    private static let service = "com.wiliwili.mac"
    private static let account = "bilibili-cookies"

    static func saveCookies(_ cookies: [String: String], account: String = account) {
        guard let data = try? JSONEncoder().encode(cookies) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func loadCookies(account: String = account) -> [String: String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    static func deleteCookies(account: String = account) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
