import Foundation
import Observation

@MainActor
@Observable
final class AccountModel {
    static let shared = AccountModel()
    private static let pendingRemoval = "bili.pendingCredentialRemoval"
    private(set) var user: MyInfo?
    private(set) var userID = "" {
        didSet {
            if self === Self.shared { RecommendationIdentities.shared.select(scope, for: .bilibili) }
        }
    }
    private(set) var sessionVersion = 0
    private(set) var message: String?
    private(set) var isRestoring = false
    private(set) var needsRemoval: Bool
    var isLoggedIn: Bool { !userID.isEmpty }
    var scope: String { isLoggedIn ? "bili-\(userID)" : "bili-guest" }

    @ObservationIgnored private var operation = 0
    @ObservationIgnored private let vault: CredentialStore
    @ObservationIgnored private let http: BiliHTTP
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetchInfo: @Sendable () async throws -> MyInfo

    init(vault: CredentialStore = .shared, http: BiliHTTP = .shared, defaults: UserDefaults = .standard,
         fetchInfo: @escaping @Sendable () async throws -> MyInfo = { try await BiliAPI.getMyInfo() }) {
        self.vault = vault
        self.http = http
        self.defaults = defaults
        self.fetchInfo = fetchInfo
        self.needsRemoval = defaults.bool(forKey: Self.pendingRemoval)
    }

    func restore() {
        guard !isRestoring, !isLoggedIn else { return }
        isRestoring = true
        Task { await restoreSavedAccount() }
    }

    func restoreSavedAccount() async {
        guard !isLoggedIn else { isRestoring = false; return }
        if needsRemoval {
            isRestoring = false
            message = "已在本机退出。上次未能移除钥匙串中的登录信息，请重试。"
            return
        }
        operation += 1
        let id = operation
        isRestoring = true
        message = nil
        defer { if operation == id { isRestoring = false } }
        do {
            guard let cookies = try await vault.read([String: String].self, account: CredentialStore.biliAccount),
                  operation == id else { return }
            guard CookieStore.isLogin(cookies) else {
                message = "保存的登录信息不完整，请重新扫码。"
                return
            }
            await activate(cookies, id: id)
        } catch {
            if operation == id { message = error.localizedDescription }
        }
    }

    private func activate(_ cookies: [String: String], id: Int) async {
        guard id == operation else { return }
        await http.cookies.replace(with: cookies)
        guard id == operation else { return }
        user = nil
        userID = cookies["DedeUserID"] ?? ""
        message = nil
        sessionVersion += 1
        isRestoring = false
        needsRemoval = false
        defaults.removeObject(forKey: Self.pendingRemoval)
        await http.clearCache()
        guard operation == id else { return }
        await refreshUser()
    }

    func refreshUser() async {
        guard isLoggedIn else { return }
        let id = operation
        do {
            let profile = try await fetchInfo()
            guard operation == id, !Task.isCancelled else { return }
            guard String(profile.mid) == userID else {
                message = "账号信息不匹配，请重新登录。"
                return
            }
            user = profile
            message = nil
        } catch let error as BiliError where error.code == -101 {
            guard id == operation, !Task.isCancelled else { return }
            await logout(expired: true)
        } catch {
            if operation == id, !error.isCancellation {
                message = "暂时无法获取个人资料，请检查网络后重试。"
            }
        }
    }

    /// Commit a complete credential before replacing an active session.
    func didLogin(cookies: [String: String]) async throws {
        try Task.checkCancellation()
        guard CookieStore.isLogin(cookies) else {
            throw BiliError(message: "登录信息不完整，请重新扫码。", code: -1)
        }
        operation += 1
        let id = operation
        isRestoring = false
        try await vault.save(cookies, account: CredentialStore.biliAccount)
        guard id == operation else { throw CancellationError() }
        await activate(cookies, id: id)
        guard operation == id, isLoggedIn else {
            throw BiliError(message: "登录已失效，请重新扫码。", code: -101)
        }
    }

    func retry() {
        if needsRemoval { Task { await logout() } }
        else if isLoggedIn { Task { await refreshUser() } }
        else { restore() }
    }

    func logout(expired: Bool = false) async {
        operation += 1
        let id = operation
        user = nil
        userID = ""
        isRestoring = false
        message = expired ? "登录已过期，请重新扫码。" : nil
        needsRemoval = true
        // If the user denies a keychain prompt, a restart must not sign them back in.
        defaults.set(true, forKey: Self.pendingRemoval)
        await http.cookies.resetToAnonymous()
        guard operation == id else { return }
        sessionVersion += 1
        await http.clearCache()
        guard operation == id else { return }
        do {
            try await vault.remove(account: CredentialStore.biliAccount)
            guard operation == id else { return }
            needsRemoval = false
            defaults.removeObject(forKey: Self.pendingRemoval)
        } catch {
            if operation == id { message = "已退出，但钥匙串中的登录信息未移除。请允许访问后重试。" }
        }
    }
}

/// 扫码登录流程，对应 wiliwili `MineQrLogin`（`fragment/mine_qr_login.cpp`）：
/// 取二维码 → 每秒轮询一次 → 已扫码待确认 / 成功 / 过期。过期后可刷新二维码。
@MainActor
@Observable
final class QRLoginModel {
    enum State: Equatable {
        case loading
        case waiting(String)  // 二维码内容
        case confirming(String)
        case expired
        case success
        case failed(String)
    }

    private(set) var state: State = .loading
    private var task: Task<Void, Never>?
    /// 上游每台设备固定一个 device_id；这里每次安装生成一次并保存。
    private static var deviceID: String {
        let key = "loginDeviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = CookieStore.randomHex(32).lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    func start() {
        task?.cancel()
        state = .loading
        task = Task {
            do {
                let (url, key) = try await BiliAPI.getLoginURL()
                try Task.checkCancellation()
                state = .waiting(url)
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    let result = try await BiliAPI.pollLogin(key: key, deviceID: Self.deviceID)
                    try Task.checkCancellation()
                    switch result {
                    case .success(let cookies):
                        try await AccountModel.shared.didLogin(cookies: cookies)
                        try Task.checkCancellation()
                        state = .success
                        return
                    case .needScan: state = .waiting(url)
                    case .needConfirm: state = .confirming(url)
                    case .expired:
                        state = .expired
                        return
                    case .error(let message):
                        state = .failed(message)
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case let failure as CredentialStore.Failure: state = .failed(failure.localizedDescription)
                case let failure as BiliError where failure.code == -101: state = .failed(failure.message)
                default: state = .failed("无法完成扫码登录，请稍后重试。")
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
