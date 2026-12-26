import Foundation
import Security

/// Use one serial actor for system prompts. No UI or network code can read entry contents via errors.
actor CredentialStore {
    static let shared = CredentialStore()
    static let biliAccount = "bilibili-cookies"

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            switch status {
            case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                "未获钥匙串访问权限。请解锁钥匙串后重试。"
            case errSecDecode:
                "保存的登录信息无法读取，请重新登录。"
            default:
                "钥匙串暂时不可用，请稍后重试。"
            }
        }
    }

    struct Operations: Sendable {
        let read: @Sendable (String) -> (OSStatus, Data?)
        let update: @Sendable (String, Data) -> OSStatus
        let insert: @Sendable (String, Data) -> OSStatus
        let remove: @Sendable (String) -> OSStatus

        static func system(service: String) -> Self {
            @Sendable func query(_ account: String) -> [String: Any] {
                [kSecClass as String: kSecClassGenericPassword,
                 kSecAttrService as String: service, kSecAttrAccount as String: account]
            }
            return Self(
                read: { account in
                    var match = query(account)
                    match[kSecReturnData as String] = true
                    match[kSecMatchLimit as String] = kSecMatchLimitOne
                    var result: AnyObject?
                    let status = SecItemCopyMatching(match as CFDictionary, &result)
                    return (status, result as? Data)
                },
                update: { account, data in
                    SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                },
                insert: { account, data in
                    var item = query(account)
                    item[kSecValueData as String] = data
                    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                    return SecItemAdd(item as CFDictionary, nil)
                },
                remove: { SecItemDelete(query($0) as CFDictionary) }
            )
        }
    }

    private let operations: Operations?
    init(operations: Operations? = nil) {
        // Never query a user's real keychain from swift test, previews or a review copy.
        let service = "com.wiliwili.mac"
        let app = Bundle.main.bundleIdentifier == service && Bundle.main.bundleURL.pathExtension == "app"
        self.operations = operations ?? (app ? .system(service: service) : nil)
    }

    func read<T: Decodable & Sendable>(_ type: T.Type, account: String) throws -> T? {
        guard let operations else { return nil }
        let (status, data) = operations.read(account)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data, let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw Failure(status: errSecDecode)
        }
        return decoded
    }

    func save<T: Encodable & Sendable>(_ value: T, account: String) throws {
        guard let operations else { throw Failure(status: errSecInteractionNotAllowed) }
        let data = try JSONEncoder().encode(value)
        var status = operations.update(account, data)
        // Deleting first would lose the previous credential on denied access or failed insert.
        if status == errSecItemNotFound { status = operations.insert(account, data) }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove(account: String) throws {
        guard let operations else { throw Failure(status: errSecInteractionNotAllowed) }
        let status = operations.remove(account)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
