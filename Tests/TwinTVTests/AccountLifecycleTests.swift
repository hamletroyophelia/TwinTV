import Foundation
import Security
import Synchronization
import Testing
@testable import TwinTV

final class FakeVault: Sendable {
    struct State: Sendable {
        var data: Data?
        var status: OSStatus = errSecSuccess
        var events: [String] = []
    }
    let state = Mutex(State())
    var store: CredentialStore {
        CredentialStore(operations: .init(
            read: { [self] _ in
                state.withLock { s in
                    s.events.append("read")
                    if s.status != errSecSuccess { return (s.status, nil) }
                    return (s.data == nil ? errSecItemNotFound : errSecSuccess, s.data)
                }
            }, update: { [self] _, data in
                state.withLock { s in
                    s.events.append("update")
                    if s.status != errSecSuccess { return s.status }
                    guard s.data != nil else { return errSecItemNotFound }
                    s.data = data
                    return errSecSuccess
                }
            }, insert: { [self] _, data in
                state.withLock { s in
                    s.events.append("insert")
                    if s.status == errSecSuccess { s.data = data }
                    return s.status
                }
            }, remove: { [self] _ in
                state.withLock { s in
                    s.events.append("remove")
                    if s.status == errSecSuccess { s.data = nil }
                    return s.status
                }
            }))
    }
}

@Suite @MainActor struct AccountLifecycleTests {
    let a = ["DedeUserID": "1", "bili_jct": "a", "SESSDATA": "a", "extra": "previous"]
    let b = ["DedeUserID": "2", "bili_jct": "b", "SESSDATA": "b"]

    @Test func credentialsUpdateBeforeInsertAndPreserveOnDenial() async throws {
        let fake = FakeVault()
        let store = fake.store
        try await store.save(a, account: "sample")
        try await store.save(b, account: "sample")
        fake.state.withLock { $0.status = errSecUserCanceled }
        await #expect(throws: CredentialStore.Failure.self) {
            try await store.save(self.a, account: "sample")
        }
        #expect(fake.state.withLock { $0.events } == ["update", "insert", "update", "update"])
        fake.state.withLock { $0.status = errSecSuccess }
        let restored = try await store.read([String: String].self, account: "sample")
        #expect(restored == b)
    }

    @Test func noProductionKeychainInTestHost() async throws {
        let value = try await CredentialStore.shared.read(String.self, account: "test-host")
        #expect(value == nil)
        await #expect(throws: CredentialStore.Failure.self) {
            try await CredentialStore.shared.save("sample", account: "test-host")
        }
    }

    @Test func rejectedLogoutDoesNotReactivateCredentials() async throws {
        let suite = "lifecycle." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeVault()
        let http = BiliHTTP()
        let store = fake.store
        try await store.save(a, account: CredentialStore.biliAccount)
        let model = AccountModel(vault: store, http: http, defaults: defaults) { throw URLError(.timedOut) }
        fake.state.withLock { $0.status = errSecUserCanceled }
        await model.restoreSavedAccount()
        #expect(!model.isLoggedIn && model.message != nil)
        fake.state.withLock { $0.status = errSecSuccess }
        await model.restoreSavedAccount()
        #expect(model.isLoggedIn && model.message != nil)
        fake.state.withLock { $0.status = errSecAuthFailed }
        await model.logout()
        #expect(model.needsRemoval && !model.isLoggedIn)
        #expect(await http.cookies.userID.isEmpty)
        fake.state.withLock { $0.status = errSecSuccess }
        let reopened = AccountModel(vault: store, http: http, defaults: defaults)
        await reopened.restoreSavedAccount()
        #expect(!reopened.isLoggedIn && reopened.needsRemoval)
        await reopened.logout()
        #expect(!reopened.needsRemoval && fake.state.withLock { $0.data == nil })
    }

    @Test func lateExpiryCannotRemoveNewSession() async throws {
        let suite = "expiry." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = BiliHTTP()
        let first = Atomic<Bool>(true)
        let (started, signal) = AsyncStream.makeStream(of: Bool.self)
        let (waiting, release) = AsyncStream.makeStream(of: Bool.self)
        let model = AccountModel(vault: FakeVault().store, http: http, defaults: defaults) {
            if first.exchange(false, ordering: .sequentiallyConsistent) {
                signal.yield(true)
                for await _ in waiting { break }
                throw BiliError(message: "expired", code: -101)
            }
            return try JSONDecoder().decode(MyInfo.self, from: Data(#"{"mid":2,"name":"second"}"#.utf8))
        }
        let old = Task { try? await model.didLogin(cookies: self.a) }
        for await _ in started { break }
        await http.cache.set("previous", data: Data(), ttl: 60)
        try await model.didLogin(cookies: b)
        release.yield(true)
        _ = await old.value
        #expect(model.user?.name == "second" && model.userID == "2")
        #expect(await http.cookies.value("extra") == nil)
        #expect(await http.cache.count == 0)
    }

    @Test func cookieAndNetworkBoundaries() async {
        #expect(!CookieStore.isLogin(["DedeUserID": "12", "bili_jct": "a"]))
        #expect(BiliHTTP.trusts(URL(string: "https://api.live.bilibili.com/x")!))
        #expect(!BiliHTTP.trusts(URL(string: "http://www.bilibili.com")!))
        #expect(!BiliHTTP.trusts(URL(string: "https://evilbilibili.com")!))
        #expect(!BiliHTTP.trusts(URL(string: "https://www.bilibili.com.example.com")!))
        let cookies = CookieStore()
        let original = await cookies.scope
        await cookies.replace(with: a)
        let loggedIn = await cookies.scope
        await cookies.resetToAnonymous()
        #expect(await cookies.scope != original)
        #expect(await cookies.scope != loggedIn)
    }

    @Test func liveWebSectionsUseUniqueRoomsAndTerminate() throws {
        let sample = Data(#"{"recommend_room_list":[{"roomid":7}],"room_list":[{"list":[{"roomid":7},{"roomid":11},{"roomid":0},{"roomid":21,"live_status":0}]}]}"#.utf8)
        let page = try JSONDecoder().decode(LiveFeed.self, from: sample)
        #expect(page.rooms.map(\.roomID) == [7,11])
        #expect(!page.hasMore)
    }

    @Test func creatorArchiveUsesPageAndDuration() throws {
        let sample = Data(#"{"page":{"pn":1,"ps":30,"count":31},"list":{"vlist":[{"aid":4,"pic":"a","bvid":"BV1","video_review":33,"length":"1:03:02","play":17,"created":71}]}}"#.utf8)
        let page = try JSONDecoder().decode(SpaceArchivePage.self, from: sample)
        let item = try #require(page.items.first)
        #expect(item.duration == 3782 && item.danmaku == 33 && item.play == 17 && item.cover == "a" && item.ctime == 71)
        #expect(page.hasNext)
    }
}
