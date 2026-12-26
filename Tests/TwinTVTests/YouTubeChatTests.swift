import Foundation
import Testing
@testable import TwinTV

/// Chat now lives outside the official video surface. Exercise the actual public payload and poller.
@MainActor @Suite struct YouTubeChatTests {
    private actor Counter {
        var calls = [String]()
        func record(_ token: String) -> Int {
            calls.append(token)
            return calls.count
        }
    }

    nonisolated static func message(_ text: String) -> LiveDanmakuMessage {
        LiveDanmakuMessage(user: "观众", text: text, color: 0xFFFFFF, guardLevel: 0)
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<250 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(done(), "聊天室状态更新超时")
    }

    @Test func parsesAuthorAndPreservesLineBreaks() throws {
        let data = Data(#"{"items":[{"snippet":{"displayMessage":"第一行\n第二行"},"authorDetails":{"displayName":"观众","profileImageUrl":"https://yt3.ggpht.com/a"}}],"pollingIntervalMillis":4500,"nextPageToken":"after"}"#.utf8)
        let page = try YouTubeDataClient.decode(data, status: 200)
        let message = try #require(page.items.first?.chat)
        #expect(message.text == "第一行\n第二行" && message.user == "观众")
        #expect(message.face == "https://yt3.ggpht.com/a" && message.badge.isEmpty)
        #expect(page.pollingIntervalMillis == 4500 && page.nextPageToken == "after")
    }

    @Test func badgesRespectPrecedence() throws {
        let rows = ["\"isChatOwner\":true,\"isChatModerator\":true", "\"isChatModerator\":true", "\"isChatSponsor\":true"]
        let entries = rows.map { "{\"snippet\":{\"displayMessage\":\"hello\"},\"authorDetails\":{\($0)}}" }.joined(separator: ",")
        let items = try YouTubeDataClient.decode(Data("{\"items\":[\(entries),{}]}".utf8), status: 200).items.compactMap(\.chat)
        #expect(items.map(\.badge) == ["主播", "管理员", "会员"])
        #expect(items.map(\.badgeColor) == [0xFFE62117, 0xFF5E84F1, 0xFF2BA640])
    }

    @Test func respectsServerInterval() {
        #expect(YouTubeLiveChatModel.interval(-5) == 2)
        #expect(YouTubeLiveChatModel.interval(2792) == 2.792)
        #expect(YouTubeLiveChatModel.interval(120000) >= 120)
    }

    @Test func emptyAndMissingMessagesAreIgnored() async throws {
        let model = YouTubeLiveChatModel { _ in
            .init(messages: [.init(user: "", text: "\n   ", color: 0, guardLevel: 0), Self.message("你好")],
                  next: nil, timeoutMs: 2000)
        }
        model.start("room")
        try await waitUntil { model.ended }
        #expect(model.messages.map(\.text) == ["你好"])
        #expect(model.error == nil)
    }

    @Test func boundsHistoryAt300() async throws {
        let model = YouTubeLiveChatModel { _ in
            .init(messages: (0..<400).map { Self.message(String($0)) }, next: nil, timeoutMs: 5000)
        }
        model.start("one")
        try await waitUntil { model.ended }
        #expect(model.messages.count == 300)
        #expect(model.messages.first?.text == "100" && model.messages.last?.text == "399")
    }

    @Test func duplicateStartKeepsOnePoller() async throws {
        let counter = Counter()
        let model = YouTubeLiveChatModel { id in
            _ = await counter.record(id)
            return .init(messages: [Self.message(id)], next: "more", timeoutMs: 4500)
        }
        model.start("room")
        try await waitUntil { !model.messages.isEmpty }
        model.start("room")
        #expect(model.messages.count == 1)
        #expect(await counter.calls == ["room"])
        model.stop()
        #expect(model.messages.isEmpty && !model.ended && model.error == nil)
    }

    @Test func retryAfterFailure() async throws {
        let counter = Counter()
        let model = YouTubeLiveChatModel { id in
            if await counter.record(id) == 1 { throw BiliError(message: "暂时中断", code: 503) }
            return .init(messages: [Self.message("已恢复")], next: nil, timeoutMs: 5000)
        }
        model.start("retry")
        try await waitUntil { model.error != nil }
        #expect(model.error == "暂时中断" && !model.ended)
        model.start("retry")
        try await waitUntil { model.ended }
        #expect(model.messages.first?.text == "已恢复" && model.error == nil)
        #expect(await counter.calls.count == 2)
    }

    @Test func stopDropsLateBatch() async throws {
        let model = YouTubeLiveChatModel { id in
            try? await Task.sleep(for: .seconds(1))
            return .init(messages: [Self.message(id)], next: nil, timeoutMs: 1)
        }
        model.start("old")
        await Task.yield()
        model.stop()
        try await Task.sleep(for: .milliseconds(10))
        #expect(model.messages.isEmpty && !model.ended && model.error == nil)
    }

    @Test func switchingRoomDropsOldResponse() async throws {
        let model = YouTubeLiveChatModel { id in
            if id == "first" { try? await Task.sleep(for: .seconds(1)) }
            return .init(messages: [Self.message(id)], next: nil, timeoutMs: 1)
        }
        model.start("first")
        await Task.yield()
        model.start("second")
        try await waitUntil { model.ended }
        #expect(model.messages.map(\.text) == ["second"])
        model.stop()
        #expect(model.messages.isEmpty)
    }

    @Test func disabledChatDoesNotExposeServerMessages() {
        let data = Data(#"{"error":{"message":"private detail","errors":[{"reason":"liveChatDisabled"}]}}"#.utf8)
        do {
            _ = try YouTubeDataClient.decode(data, status: 403)
            Issue.record("Expected YouTube to reject disabled chat")
        } catch let error as BiliError {
            #expect(error.message.contains("已关闭") && !error.message.contains("private detail"))
        } catch { Issue.record(error) }
    }
}
