import Foundation
import Observation

/// Google OAuth and optional public Data API key are separate from the embedded player.
/// TwinTV never reads browser sessions. The player owns its own nonpersistent WebKit store.
@MainActor @Observable
final class YouTubeAccount {
    typealias Grant = YouTubeOAuth.Grant
    static let shared = YouTubeAccount()
    static let grantAccount = "youtube.oauth.readonly"
    static let keyAccount = "youtube.data-api"
    private static let pendingRemoval = "youtube.pendingCredentialRemoval"
    private static let keyConfigured = "youtube.hasDataKey"
    private static let accountConfigured = "youtube.hasOAuth"
    private(set) var sessionVersion = 0
    private(set) var sessionExpired = false
    private(set) var working = false
    private(set) var notice: String?
    private(set) var needsRemoval: Bool
    private(set) var restoring = false
    private(set) var hasAPIKey = false
    private(set) var channelID: String? {
        didSet {
            if self === Self.shared { RecommendationIdentities.shared.select(scope, for: .youtube) }
        }
    }
    var isLoggedIn: Bool { channelID != nil && !sessionExpired }
    var scope: String { channelID.map { "yt-\($0)" } ?? "yt-guest" }
    var dataAvailable: Bool { isLoggedIn || hasAPIKey }

    @ObservationIgnored private let store: CredentialStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let refreshGrant: @Sendable (Grant) async throws -> Grant
    @ObservationIgnored private let revokeGrant: @Sendable (Grant) async throws -> Void
    @ObservationIgnored private var grant: Grant?
    @ObservationIgnored private var apiKey: String?
    @ObservationIgnored private var refreshTask: Task<Grant, Error>?
    private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(store: CredentialStore = .shared, defaults: UserDefaults = .standard,
         refresh: @escaping @Sendable (Grant) async throws -> Grant = YouTubeOAuth.refresh,
         revoke: @escaping @Sendable (Grant) async throws -> Void = YouTubeOAuth.revoke) {
        refreshGrant = refresh
        revokeGrant = revoke
        self.store = store
        self.defaults = defaults
        needsRemoval = defaults.bool(forKey: Self.pendingRemoval)
    }

    func restore() async {
        guard !working, !restoring, !isLoggedIn else { return }
        let id = generation
        YouTubeLibrary.trimDisplayCache(defaults: defaults)
        restoring = true
        defer { restoring = false }
        notice = nil
        do {
            if defaults.bool(forKey: Self.keyConfigured) {
                let key = try await store.read(String.self, account: Self.keyAccount)
                guard id == generation else { return }
                apiKey = key
                hasAPIKey = key != nil
            }
            if needsRemoval {
                notice = "已在本机断开连接。钥匙串里的授权信息仍待移除。"
            } else if defaults.bool(forKey: Self.accountConfigured) {
                let saved = try await store.read(Grant.self, account: Self.grantAccount)
                guard id == generation else { return }
                grant = saved
                if let saved, saved.expires.timeIntervalSinceNow <= 90 {
                    // Validate expired grants before revealing an account's library.
                    _ = try await access()
                    guard id == generation else { return }
                }
                channelID = grant?.channelID
            }
            if hasAPIKey || channelID != nil { sessionVersion += 1 }
        } catch {
            if id == generation {
                grant = nil
                if hasAPIKey { sessionVersion += 1 }
                notice = Self.describe(error)
            }
        }
    }

    func configureAPIKey(_ input: String) async {
        guard !working, !restoring else { return }
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.isEmpty || ((16...256).contains(key.utf8.count) && key.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0))
        })) else { notice = "请检查 API 密钥是否完整。"; return }
        working = true
        defer { working = false }
        do {
            if key.isEmpty {
                try await store.remove(account: Self.keyAccount)
            } else {
                try await store.save(key, account: Self.keyAccount)
            }
            apiKey = key.isEmpty ? nil : key
            hasAPIKey = !key.isEmpty
            defaults.set(hasAPIKey, forKey: Self.keyConfigured)
            sessionVersion += 1
            notice = key.isEmpty ? "已移除公开数据密钥。" : "密钥已存入钥匙串。下次搜索会使用 YouTube Data API。"
        } catch { notice = Self.describe(error) }
    }

    func connect(file: URL) {
        guard !working, !restoring, !needsRemoval, !isLoggedIn else { return }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard file.isFileURL, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 64 * 1024, let data = try? Data(contentsOf: file),
              let client = try? YouTubeOAuth.Client.parse(data) else {
            notice = YouTubeOAuth.Failure.invalidConfiguration.localizedDescription
            return
        }
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        let id = generation
        working = true
        notice = nil
        loginTask = Task {
            defer {
                if id == generation { working = false; loginTask = nil }
            }
            do {
                let result = try await GoogleAuthorizationSession(client: client).signIn()
                try Task.checkCancellation()
                guard id == generation else { return }
                try await store.save(result, account: Self.grantAccount)
                guard id == generation else { return }
                grant = result
                channelID = result.channelID
                sessionExpired = false
                needsRemoval = false
                defaults.set(true, forKey: Self.accountConfigured)
                defaults.removeObject(forKey: Self.pendingRemoval)
                sessionVersion += 1
                await YouTubeAPI.invalidateChannelInfoCache()
            } catch {
                if id == generation { notice = Self.describe(error) }
            }
        }
    }

    var waitingForBrowser: Bool { loginTask != nil }
    func cancel() { loginTask?.cancel() }
    func showNotice(_ message: String) { notice = message }

    /// No refresh request is shared across a sign-out or an account switch.
    func access() async throws -> YouTubeDataClient.Access? {
        if let grant, !sessionExpired {
            if grant.expires.timeIntervalSinceNow > 90 { return .oauth(grant.access) }
            let id = generation
            if let refreshTask {
                let result = try await refreshTask.value
                guard generation == id else { throw CancellationError() }
                return .oauth(result.access)
            }
            // All waiters share the result of the keychain write too. A denied update
            // must not give one caller a token while another falls back to guest.
            let task = Task { [weak self, refreshGrant] in
                let renewed = try await refreshGrant(grant)
                try Task.checkCancellation()
                guard let self, id == self.generation else { throw CancellationError() }
                try await self.store.save(renewed, account: Self.grantAccount)
                guard id == self.generation else { throw CancellationError() }
                self.grant = renewed
                return renewed
            }
            refreshTask = task
            defer { if id == generation { refreshTask = nil } }
            do {
                let renewed = try await task.value
                guard id == generation else { throw CancellationError() }
                return .oauth(renewed.access)
            } catch YouTubeOAuth.Failure.expired {
                if id == generation { await markExpired(access: grant.access) }
                throw YouTubeOAuth.Failure.expired
            }
        }
        return apiKey.map { .key($0) }
    }

    func markExpired(access: String) async {
        guard grant?.access == access, !sessionExpired else { return }
        await disconnect(expired: true)
    }

    func logout() async {
        guard !working, !restoring else { return }
        await disconnect(expired: false)
    }

    private func disconnect(expired: Bool) async {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        let old = grant
        working = true
        defer { working = false }
        if let old {
            // Keep the user's own lists and positions. Discard display data retrieved with this grant.
            let library = YouTubeLibrary(defaults: defaults, scope: "yt-" + old.channelID)
            library.clearLabels()
            if self === Self.shared {
                InterestStore.shared.clear(.youtube, scope: library.scope)
                RecFeedback.shared.clear(.youtube, scope: library.scope)
            }
        }
        grant = nil
        channelID = nil
        sessionExpired = expired
        sessionVersion += 1
        notice = expired ? YouTubeOAuth.Failure.expired.localizedDescription : nil
        needsRemoval = true
        defaults.set(true, forKey: Self.pendingRemoval)
        defaults.removeObject(forKey: Self.accountConfigured)
        await YouTubeAPI.invalidateChannelInfoCache()
        do {
            try await store.remove(account: Self.grantAccount)
            defaults.removeObject(forKey: Self.pendingRemoval)
            needsRemoval = false
        } catch { notice = "已在本机断开连接。请允许访问后重试移除钥匙串里的授权信息。" }
        if let old, !expired {
            do { try await revokeGrant(old) }
            catch { notice = "已在本机断开连接。未能确认远端撤销，请在 Google 账号中管理访问权限。" }
        }
    }

    static func describe(_ error: Error) -> String {
        if error.isCancellation { return YouTubeOAuth.Failure.cancelled.localizedDescription }
        if error is CredentialStore.Failure || error is YouTubeOAuth.Failure { return error.localizedDescription }
        return "连接 YouTube 失败，请检查网络和接口配置后重试。"
    }
}
