import Foundation
import Observation

/// 评论分页，移植自 wiliwili `CommentRequest`（`presenter/comment_related.cpp`）：
/// 第一页请求 next=0；每次返回后若未到底，用 cursor.next 作为下一页；到底后不再请求。
/// 切换排序（热门/时间）时从第一页重新开始；`generation` 丢弃切换前的旧结果。
@MainActor
@Observable
final class CommentsModel {
    enum Mode: Int, CaseIterable {
        case hot = 3
        case time = 2

        var title: String {
            switch self {
            case .hot: tr("wiliwili/player/comment_sort/sort_top")
            case .time: tr("wiliwili/player/comment_sort/sort_new")
            }
        }
    }

    let oid: UInt64
    let type: Int
    private(set) var comments: [Comment] = []
    private(set) var total = 0
    private(set) var isEnd = false
    private(set) var loading = false
    private(set) var error: String?
    var mode: Mode = .hot {
        didSet { if mode != oldValue { reload() } }
    }

    private var next = 0
    private var generation: UInt64 = 0
    private var pageTask: Task<Void, Never>?
    private var threadTasks: [UInt64: Task<Void, Never>] = [:]

    /// 一条评论展开后的楼中楼。
    struct Thread {
        var replies: [Comment] = []
        var total = 0
        var nextPage = 1
        var loading = false
        var isEnd = false
        var error: String?
    }

    /// 已展开的楼中楼，键是所在楼的评论编号。
    private(set) var threads: [UInt64: Thread] = [:]
    /// 正在发送评论。
    private(set) var sending = false

    init(oid: UInt64, type: Int = 1) {
        self.oid = oid
        self.type = type
    }

    // MARK: - 楼中楼

    func isExpanded(_ root: Comment) -> Bool { threads[root.rpid] != nil }

    /// 展开 / 收起一条评论的全部回复。
    func toggleThread(_ root: Comment) {
        if threads[root.rpid] != nil {
            threadTasks.removeValue(forKey: root.rpid)?.cancel()
            threads[root.rpid] = nil
        } else {
            threads[root.rpid] = Thread(total: root.rcount)
            loadMoreReplies(root)
        }
    }

    func loadMoreReplies(_ root: Comment) {
        guard var thread = threads[root.rpid], !thread.loading, !thread.isEnd else { return }
        thread.loading = true
        thread.error = nil
        threads[root.rpid] = thread
        let page = thread.nextPage, rpid = root.rpid, token = generation
        threadTasks[rpid]?.cancel()
        threadTasks[rpid] = Task {
            do {
                let result = try await BiliAPI.getSubReplies(oid: oid, root: rpid, page: page, type: type)
                guard token == generation, !Task.isCancelled, var thread = threads[rpid] else { return }
                // 自己刚发的回复已经插在列表里：翻页时别重复。
                let known = Set(thread.replies.map(\.rpid))
                thread.replies += result.replies.filter { !known.contains($0.rpid) }
                thread.total = max(result.count, thread.replies.count)
                thread.nextPage = page + 1
                thread.isEnd = result.replies.isEmpty || page * max(1, result.size) >= result.count
                thread.loading = false
                threads[rpid] = thread
            } catch is CancellationError {
                return
            } catch {
                guard token == generation, var thread = threads[rpid] else { return }
                thread.loading = false
                thread.error = (error as? BiliError)?.message ?? error.localizedDescription
                threads[rpid] = thread
            }
        }
    }

    // MARK: - 点赞

    /// 把某条评论（一级评论或楼中楼里的）换成变换后的样子。
    private func update(_ rpid: UInt64, _ change: (Comment) -> Comment) {
        if let i = comments.firstIndex(where: { $0.rpid == rpid }) { comments[i] = change(comments[i]) }
        for (root, thread) in threads {
            if let i = thread.replies.firstIndex(where: { $0.rpid == rpid }) {
                threads[root]?.replies[i] = change(thread.replies[i])
            }
        }
    }

    /// 点赞 / 取消点赞。先改界面，失败再改回去并返回 B 站给的原因。只在用户点击时调用。
    func toggleLike(_ comment: Comment) async -> String? {
        let target = !comment.isLiked
        update(comment.rpid) { $0.isLiked == target ? $0 : $0.togglingLike() }
        do {
            try await BiliAPI.likeComment(oid: oid, rpid: comment.rpid, like: target, type: type)
            return nil
        } catch {
            update(comment.rpid) { $0.isLiked == target ? $0.togglingLike() : $0 }
            return (error as? BiliError)?.message ?? error.localizedDescription
        }
    }

    // MARK: - 发评论

    /// 回复的对象：所在的楼，以及楼里被回复的那一条（直接回复楼主时为 nil）。
    struct ReplyTarget: Equatable {
        var root: Comment
        var parent: Comment?
        var name: String { (parent ?? root).member.uname }
    }

    /// 发评论 / 回复。成功返回 nil，失败返回 B 站给出的原因。只在用户点“发送”时调用。
    func post(_ text: String, replyTo target: ReplyTarget?) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "内容不能为空" }
        guard !sending else { return nil }
        sending = true
        defer { sending = false }
        // 回复楼中楼里的某个人：按 B 站的格式在前面加“回复 @名字 :”。
        let message = target?.parent.map { "回复 @\($0.member.uname) :\(text)" } ?? text
        do {
            let created = try await BiliAPI.addComment(
                oid: oid, message: message, root: target?.root.rpid ?? 0, parent: target?.parent?.rpid ?? 0, type: type)
            if let target {
                if let i = comments.firstIndex(where: { $0.rpid == target.root.rpid }) { comments[i].rcount += 1 }
                if let created {
                    var thread = threads[target.root.rpid] ?? Thread(total: target.root.rcount, isEnd: false)
                    thread.replies.append(created)
                    thread.total += 1
                    threads[target.root.rpid] = thread
                }
            } else {
                total += 1
                // 新评论放在置顶评论之后的第一条。
                if let created { comments.insert(created, at: comments.prefix { $0.top }.count) }
            }
            return nil
        } catch {
            return (error as? BiliError)?.message ?? error.localizedDescription
        }
    }

    /// 关闭播放页或切换排序时取消全部在途评论与楼中楼请求。
    func cancelAll() {
        generation &+= 1
        pageTask?.cancel()
        pageTask = nil
        for task in threadTasks.values { task.cancel() }
        threadTasks.removeAll()
        loading = false
    }

    func reload() {
        cancelAll()
        threads = [:]
        comments = []
        next = 0
        isEnd = false
        loadMore()
    }

    func loadMore() {
        guard !loading, !isEnd else { return }
        loading = true
        error = nil
        let token = generation
        let page = next
        pageTask?.cancel()
        pageTask = Task {
            do {
                let result = try await BiliAPI.getComments(oid: oid, next: page, mode: mode.rawValue, type: type)
                guard token == generation, !Task.isCancelled else { return }
                // 置顶评论只在第一页出现。
                comments += (page == 0 ? result.topReplies : []) + result.replies
                total = result.allCount
                isEnd = result.isEnd || result.replies.isEmpty
                if !result.isEnd { next = result.next }
            } catch is CancellationError {
                return
            } catch {
                guard token == generation else { return }
                self.error = (error as? BiliError)?.message ?? error.localizedDescription
            }
            if token == generation { loading = false }
        }
    }
}
