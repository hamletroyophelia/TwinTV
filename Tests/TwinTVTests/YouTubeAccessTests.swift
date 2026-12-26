import Foundation
import Security
import Testing
import Synchronization
@testable import TwinTV

@MainActor @Suite struct YouTubeAccessTests {
    let client = YouTubeOAuth.Client(client_id: "example.apps.googleusercontent.com", client_secret: "fake-example")
    let channel = "UCLA_DiR1FfKNvjuUpBHmylQ"

    @Test func onlyInstalledClientFiles() throws {
        let data = Data(#"{"installed":{"client_id":"unit.apps.googleusercontent.com"}}"#.utf8)
        #expect(try YouTubeOAuth.Client.parse(data).client_id == "unit.apps.googleusercontent.com")
        for invalid in [#"{"web":{"client_id":"unit.apps.googleusercontent.com"}}"#,
                        #"{"installed":{"client_id":"unit.apps.googleusercontent.com.invalid"}}"#,
                        #"{"installed":{"client_id":"a\nb.apps.googleusercontent.com"}}"#,
                        String(repeating: " ", count: 65537)] {
            #expect(throws: YouTubeOAuth.Failure.invalidConfiguration) {
                try YouTubeOAuth.Client.parse(Data(invalid.utf8))
            }
        }
    }

    @Test func pkceLoopbackAndReadonlyScope() throws {
        let first = YouTubeOAuth.Authorization(client: client)
        let second = YouTubeOAuth.Authorization(client: client)
        let url = try #require(first.url(port: 43210))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(url.scheme == "https" && url.host == "accounts.google.com")
        #expect(!url.absoluteString.contains("fake-example") && !url.absoluteString.contains(first.verifier))
        #expect(fields["redirect_uri"] == "http://127.0.0.1:43210/")
        #expect(fields["scope"] == "https://www.googleapis.com/auth/youtube.readonly")
        #expect(fields["state"] == first.state && first.state != second.state)
        #expect(fields["code_challenge_method"] == "S256")
        #expect(fields["code_challenge"]?.count == 43 && first.verifier != second.verifier)
    }

    @Test func callbackRequiresCorrectHostAndSingleState() throws {
        let flow = YouTubeOAuth.Authorization(client: client)
        func response(_ path: String, host: String = "127.0.0.1:43210") -> Result<String, YouTubeOAuth.Failure>? {
            flow.response(request: "GET \(path) HTTP/1.1\r\nHost: \(host)\r\n\r\n", port: 43210)
        }
        let path = "/?state=\(flow.state)&code=from%2Bgoogle"
        #expect(response(path) == .success("from+google"))
        #expect(response(path + "&state=\(flow.state)") == nil)
        #expect(response(path + "&code=duplicate") == nil)
        #expect(response(path, host: "127.0.0.1:43211") == nil)
        #expect(response("/favicon.ico") == nil)
        #expect(response("/?state=stale&code=ignore") == nil)
        #expect(response("/?state=\(flow.state)&error=access_denied") == .failure(.denied))
    }

    @Test func browserRefusalTerminatesLocalListener() async {
        var opened = false
        let auth = GoogleAuthorizationSession(client: client, open: { url in
            opened = url.host == "accounts.google.com"
            return false
        })
        do {
            _ = try await auth.signIn()
            Issue.record("授权不应在浏览器拒绝打开时成功")
        } catch { #expect(error as? YouTubeOAuth.Failure == .unavailable) }
        #expect(opened)
    }

    @Test func browserDenialOverRealLoopbackCompletesAndCanRetry() async throws {
        let local = URLSession(configuration: .ephemeral)
        defer { local.invalidateAndCancel() }
        for _ in 0..<2 {
            var callback: URL?
            let auth = GoogleAuthorizationSession(client: client, open: { url in
                let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard let target = fields.first(where: { $0.name == "redirect_uri" })?.value,
                      let state = fields.first(where: { $0.name == "state" })?.value else { return false }
                callback = URL(string: target + "?error=access_denied&state=" + state)
                return true
            })
            let task = Task { try await auth.signIn() }
            defer { task.cancel() }
            for _ in 0..<150 where callback == nil { try await Task.sleep(for: .milliseconds(10)) }
            let url = try #require(callback)
            try #require(url.host == "127.0.0.1")
            let (_, response) = try await local.data(for: URLRequest(url: url, timeoutInterval: 3))
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            do {
                _ = try await task.value
                Issue.record("拒绝授权时不能进入账号。")
            } catch { #expect(error as? YouTubeOAuth.Failure == .denied) }
        }
    }

    @Test func accessHeadersOnly() throws {
        for access in [YouTubeDataClient.Access.key("unit-test-key"), .oauth("readonly-token")] {
            let request = try YouTubeDataClient(access: access).request(.search, ["q": "A & B", "part": "snippet"], page: "next/a?b")
            let url = try #require(request.url)
            #expect(url.scheme == "https" && url.host?.hasSuffix(".googleapis.com") == true)
            #expect(!url.absoluteString.contains("unit-test-key") && !url.absoluteString.contains("readonly-token"))
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == (access.authorized ? "Bearer readonly-token" : nil))
            #expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key") == (access.authorized ? nil : "unit-test-key"))
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(fields.contains(.init(name: "pageToken", value: "next/a?b")))
            #expect(fields.contains(.init(name: "q", value: "A & B")))
        }
    }

    @Test func keyRemovalPreservesValueOnFailure() async throws {
        let name = "TwinTV.Key.Test.\(UUID())"
        let db = try #require(UserDefaults(suiteName: name))
        defer { db.removePersistentDomain(forName: name) }
        let vault = FakeVault()
        let account = YouTubeAccount(store: vault.store, defaults: db)
        await account.configureAPIKey("short")
        #expect(!account.hasAPIKey && !account.isLoggedIn)
        await account.configureAPIKey("local-key-only-for-test")
        #expect(account.dataAvailable && !account.isLoggedIn)
        #expect(!String(describing: db.persistentDomain(forName: name)).contains("local-key-only-for-test"))
        vault.state.withLock { $0.status = errSecUserCanceled }
        await account.configureAPIKey("")
        #expect(account.hasAPIKey && account.notice != nil)
        vault.state.withLock { $0.status = errSecSuccess }
        let restored = YouTubeAccount(store: vault.store, defaults: db)
        await restored.restore()
        #expect(restored.hasAPIKey && !restored.isLoggedIn)
        await restored.configureAPIKey("")
        #expect(!restored.hasAPIKey && !restored.dataAvailable)
    }

    @Test func expiredGrantFallsBackToGuestWithoutErasingHistory() async throws {
        let name = "TwinTV.Grant.Test.\(UUID())"
        let db = try #require(UserDefaults(suiteName: name))
        defer { db.removePersistentDomain(forName: name) }
        let store = FakeVault().store
        let grant = YouTubeOAuth.Grant(client: client, channelID: channel, access: "unit-old", refresh: "",
                                       expires: Date().addingTimeInterval(-90))
        try await store.save(grant, account: YouTubeAccount.grantAccount)
        db.set(true, forKey: "youtube.hasOAuth")
        let account = YouTubeAccount(store: store, defaults: db)
        let library = YouTubeLibrary(defaults: db, scope: "yt-" + channel)
        library.set("0123456789A", in: .star, enabled: true)
        library.remember(id: "0123456789A", title: "Science", channel: "Space", channelID: channel)
        await account.restore()
        #expect(account.sessionExpired && !account.isLoggedIn && account.scope == "yt-guest")
        let saved = try await store.read(YouTubeOAuth.Grant.self, account: YouTubeAccount.grantAccount)
        #expect(saved == nil && !db.bool(forKey: "youtube.hasOAuth"))
        #expect(library.cached("0123456789A") == nil && library.contains("0123456789A", in: .star))
    }

    @Test func transientRefreshFailurePreservesCredentialAndUserCanRetry() async throws {
        let name = "TwinTV.Grant.Test.\(UUID())"
        let db = try #require(UserDefaults(suiteName: name))
        defer { db.removePersistentDomain(forName: name) }
        let store = FakeVault().store
        let old = YouTubeOAuth.Grant(client: client, channelID: channel, access: "unit-old", refresh: "stored",
                                     expires: Date().addingTimeInterval(-90))
        try await store.save(old, account: YouTubeAccount.grantAccount)
        db.set(true, forKey: "youtube.hasOAuth")
        let offline = YouTubeAccount(store: store, defaults: db, refresh: { _ in throw URLError(.notConnectedToInternet) })
        await offline.restore()
        #expect(!offline.isLoggedIn && !offline.sessionExpired && offline.notice != nil)
        let saved = try await store.read(YouTubeOAuth.Grant.self, account: YouTubeAccount.grantAccount)
        #expect(saved?.refresh == old.refresh && db.bool(forKey: "youtube.hasOAuth"))
        let account = YouTubeAccount(store: store, defaults: db, refresh: { item in
            .init(client: item.client, channelID: item.channelID, access: "unit-new", refresh: item.refresh,
                  expires: Date().addingTimeInterval(3600))
        }, revoke: { _ in throw URLError(.notConnectedToInternet) })
        await account.restore()
        #expect(account.isLoggedIn && account.scope == "yt-" + channel)
        await account.markExpired(access: "unit-old")
        #expect(!account.sessionExpired)
        await account.logout()
        #expect(!account.isLoggedIn && account.notice?.contains("远端撤销") == true)
        let removed = try await store.read(YouTubeOAuth.Grant.self, account: YouTubeAccount.grantAccount)
        #expect(removed == nil)
    }

    @Test func refreshWaitersDoNotUseTokensUntilSaved() async throws {
        let suite = "TwinTV.Refresh.\(UUID())"
        let db = try #require(UserDefaults(suiteName: suite))
        defer { db.removePersistentDomain(forName: suite) }
        let fake = FakeVault()
        let store = fake.store
        let old = YouTubeOAuth.Grant(client: client, channelID: channel, access: "old", refresh: "example",
                                     expires: Date().addingTimeInterval(-5))
        try await store.save(old, account: YouTubeAccount.grantAccount)
        db.set(true, forKey: "youtube.hasOAuth")
        let count = Mutex(0)
        let account = YouTubeAccount(store: store, defaults: db, refresh: { previous in
            count.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(120))
            return .init(client: previous.client, channelID: previous.channelID, access: "renewed",
                         refresh: previous.refresh, expires: Date().addingTimeInterval(3600))
        })
        let restoration = Task { await account.restore() }
        for _ in 0..<100 where count.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        fake.state.withLock { $0.status = errSecUserCanceled }
        await #expect(throws: CredentialStore.Failure.self) { try await account.access() }
        await restoration.value
        #expect(count.withLock { $0 } == 1)
        #expect(!account.isLoggedIn && account.notice != nil)
        fake.state.withLock { $0.status = errSecSuccess }
        let preserved = try await store.read(YouTubeOAuth.Grant.self, account: YouTubeAccount.grantAccount)
        #expect(preserved?.access == old.access)
        await account.restore()
        #expect(account.isLoggedIn)
    }

    @Test func localListsAndLabelsArePartitionedAndBounded() throws {
        let name = "TwinTV.Library.Test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let guest = YouTubeLibrary(defaults: defaults, scope: "yt-guest")
        let signedIn = YouTubeLibrary(defaults: defaults, scope: "yt-" + channel)
        let id = "abcdefghijk"
        guest.remember(id: id, title: "Spacewalk", channel: "NASA", channelID: channel)
        guest.set(id, in: .star, enabled: true)
        guest.set(id, in: .later, enabled: true)
        guest.set(id, in: .channels, enabled: true)
        #expect(guest.ids(.channels).isEmpty)
        guest.set(channel, in: .channels, enabled: true)
        guest.set(id, in: .star, enabled: true)
        #expect(guest.ids(.star) == [id] && guest.ids(.channels) == [channel])
        #expect(signedIn.cached(id) == nil && signedIn.ids(.star).isEmpty && signedIn.ids(.channels).isEmpty)
        for i in 0..<301 { guest.set(String(format: "%011d", i), in: .watched, enabled: true) }
        guest.set(id, in: .watched, enabled: true)
        #expect(guest.ids(.watched).count == 300)
        let page = guest.records(.watched, page: nil)
        #expect(page.videos.count == 30 && page.continuation == "30" && page.videos.first?.title == "Spacewalk")
        #expect(guest.records(.watched, page: "290").videos.count == 10)
        #expect(guest.records(.watched, page: "380").videos.isEmpty)
        guest.clearHistory()
        #expect(guest.ids(.watched).isEmpty && guest.contains(id, in: .later))
        #expect(guest.cached(id)?.channelID == channel)
        signedIn.set(id, in: .star, enabled: true)
        let search = SearchHistory(defaults: defaults)
        search.record("space", in: guest.scope)
        let progress = PlaybackProgress(scope: guest.scope, defaults: defaults)
        progress.save(id, time: 12, duration: 100)
        guest.clearLocalData()
        #expect(guest.cached(id) == nil && guest.ids(.star).isEmpty && guest.ids(.channels).isEmpty)
        #expect(progress.position(id) == nil && search.entries(guest.scope).isEmpty)
        #expect(signedIn.contains(id, in: .star))
    }
}
