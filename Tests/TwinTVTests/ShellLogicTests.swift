import Testing
@testable import TwinTV

@Suite("主窗口浮层进出")
struct ShellLogicTests {
    @Test func 最上面一层才算当前页() {
        var state = ShellLogic.Snapshot(searching: true, upSpace: true, hasVideo: true, mini: true)
        #expect(ShellLogic.front(state) == .up)

        state.mini = false
        #expect(ShellLogic.front(state) == .video)

        state.season = true
        #expect(ShellLogic.front(state) == .season)

        state.images = true
        #expect(ShellLogic.front(state) == .images)
    }

    @Test func 切栏目关掉盖住页面的浮层并把视频收成小窗() {
        let state = ShellLogic.Snapshot(
            searching: true, queue: true, season: true, upSpace: true, images: true, hasVideo: true, mini: false)
        let next = ShellLogic.reduce(state, .section)
        #expect(next.searching == false)
        #expect(next.queue == false)
        #expect(next.season == false)
        #expect(next.upSpace == false)
        #expect(next.images == false)
        #expect(next.hasVideo == true)
        #expect(next.mini == true)
    }

    @Test func 搜索会盖过番剧和空间页() {
        let state = ShellLogic.Snapshot(season: true, upSpace: true, hasVideo: true, mini: false)
        let next = ShellLogic.reduce(state, .search)
        #expect(next.searching == true)
        #expect(next.season == false)
        #expect(next.upSpace == false)
        #expect(next.mini == true)
        #expect(ShellLogic.front(next) == .search)
    }

    @Test func 清单已经在最上面时再打开就关掉() {
        let open = ShellLogic.Snapshot(queue: true, hasVideo: true, mini: true)
        let closed = ShellLogic.reduce(open, .queue)
        #expect(closed.queue == false)
        #expect(closed.hasVideo == true)
        #expect(closed.mini == true)

        let covered = ShellLogic.Snapshot(queue: true, season: true)
        let revealed = ShellLogic.reduce(covered, .queue)
        #expect(revealed.queue == true)
        #expect(revealed.season == false)
        #expect(ShellLogic.front(revealed) == .queue)
    }

    @Test func 打开空间页保留搜索并收起视频() {
        let state = ShellLogic.Snapshot(searching: true, queue: true, live: true, hasVideo: true, mini: false)
        let next = ShellLogic.reduce(state, .profile)
        #expect(next.searching == true)
        #expect(next.queue == false)
        #expect(next.live == false)
        #expect(next.mini == true)
        #expect(ShellLogic.front(next) == .search)
    }

    @Test func 快捷键只在真正盖住播放页时停用() {
        let watching = ShellLogic.Snapshot(searching: true, upSpace: true, hasVideo: true, mini: false)
        #expect(ShellLogic.blocksShortcuts(watching) == false)

        var mini = watching
        mini.mini = true
        #expect(ShellLogic.blocksShortcuts(mini) == true)

        var pictures = watching
        pictures.images = true
        #expect(ShellLogic.blocksShortcuts(pictures) == true)

        let browsing = ShellLogic.Snapshot()
        #expect(ShellLogic.blocksShortcuts(browsing) == false)
    }

    @Test func 关掉清单或下载不会露出下面另一层() {
        let queueOverSearch = ShellLogic.Snapshot(searching: true, queue: true, downloads: true, hasVideo: true, mini: true)
        let closedQueue = ShellLogic.reduce(queueOverSearch, .queue)
        #expect(closedQueue.queue == false)
        #expect(closedQueue.downloads == false)
        #expect(closedQueue.searching == false)
        #expect(closedQueue.mini == true)
        #expect(ShellLogic.front(closedQueue) == nil)

        let downloadsOverSearch = ShellLogic.Snapshot(searching: true, downloads: true, hasVideo: true, mini: true)
        let closedDownloads = ShellLogic.reduce(downloadsOverSearch, .downloads)
        #expect(closedDownloads.downloads == false)
        #expect(closedDownloads.searching == false)
        #expect(ShellLogic.front(closedDownloads) == nil)
    }

    @Test func 返回逐层退下并在视频页收成小窗() {
        var state = ShellLogic.Snapshot(searching: true, upSpace: true, hasVideo: true, mini: false)
        state = ShellLogic.dismiss(state)
        #expect(state.mini == true)
        #expect(state.upSpace == true)
        #expect(state.searching == true)
        #expect(ShellLogic.front(state) == .up)

        state = ShellLogic.dismiss(state)
        #expect(state.upSpace == false)
        #expect(state.searching == true)
        #expect(state.mini == true)
        #expect(ShellLogic.front(state) == .search)

        state = ShellLogic.dismiss(state)
        #expect(state.searching == false)
        #expect(state.hasVideo == true)
        #expect(state.mini == true)
        #expect(ShellLogic.front(state) == nil)

        let stayed = ShellLogic.dismiss(state)
        #expect(stayed == state)
    }

    @Test func 连播留在小窗点开的卡片才展开() {
        let chosen = ShellLogic.playbackHandoff(.chosen)
        #expect(chosen.clearPanels == true)
        #expect(chosen.expand == true)

        let continued = ShellLogic.playbackHandoff(.continued)
        #expect(continued.clearPanels == false)
        #expect(continued.expand == false)
    }

    @Test func 离开结束页后不再倒计时() {
        #expect(ShellLogic.endScreenCountsDown(autoAdvances: true, hasNext: true, held: false))
        #expect(ShellLogic.endScreenCountsDown(autoAdvances: true, hasNext: true, held: true) == false)
        #expect(ShellLogic.endScreenCountsDown(autoAdvances: false, hasNext: true, held: false) == false)
        #expect(ShellLogic.endScreenCountsDown(autoAdvances: true, hasNext: false, held: false) == false)
    }
}
