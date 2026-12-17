import Foundation
import Observation

/// 账号状态：启动时从钥匙串恢复 Cookie，扫码登录、退出登录，提供当前用户信息。
/// 对应 wiliwili `MineQrLogin`（扫码）与 `ProgramConfig` 中 Cookie 的读写。
///
/// 进程内只有一个实例（`AccountModel.shared`），所有窗口共用同一账号。
@MainActor
@Observable
final class AccountModel {
    static let shared = AccountModel()

    private(set) var user: MyInfo?
    private(set) var isLoggedIn = false
    /// 每次登录或退出加一；依赖账号的页面据此重新加载。
    private(set) var sessionVersion = 0

    private init() {}

    /// 启动时调用：恢复钥匙串里的 Cookie，并校验登录是否仍有效。
    func restore() {
        guard let cookies = Keychain.loadCookies() else { return }
        Task {
            await BiliHTTP.shared.cookies.set(cookies)
            isLoggedIn = await BiliHTTP.shared.cookies.hasLoginInfo
            sessionVersion += 1
            await refreshUser()
        }
    }

    func refreshUser() async {
        guard isLoggedIn else { return }
        do {
            user = try await BiliAPI.getMyInfo()
        } catch let error as BiliError where error.code == -101 {
            // -101：账号未登录（Cookie 已失效）。
            await logout()
        } catch {}
    }

    func didLogin(cookies: [String: String]) async {
        await BiliHTTP.shared.cookies.set(cookies)
        Keychain.saveCookies(await BiliHTTP.shared.cookies.all())
        isLoggedIn = await BiliHTTP.shared.cookies.hasLoginInfo
        sessionVersion += 1
        await refreshUser()
    }

    func logout() async {
        Keychain.deleteCookies()
        await BiliHTTP.shared.cookies.resetToAnonymous()
        user = nil
        isLoggedIn = false
        sessionVersion += 1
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
                state = .waiting(url)
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    switch try await BiliAPI.pollLogin(key: key, deviceID: Self.deviceID) {
                    case .success(let cookies):
                        await AccountModel.shared.didLogin(cookies: cookies)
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
                state = .failed((error as? BiliError)?.message ?? error.localizedDescription)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
