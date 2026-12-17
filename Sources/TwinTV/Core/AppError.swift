import Foundation

/// 前后端通信统一错误归一化：区分用户/生命周期取消与真实网络/业务错误，
/// 避免各处 View 和 Presenter 重复解析错误或把 “cancelled” 展示给用户。
extension Error {
    /// 是否属于任务取消（切页、刷新、关闭播放器等正常行为，不应向用户报错）。
    var isCancellation: Bool {
        if self is CancellationError { return true }
        if let urlError = self as? URLError, urlError.code == .cancelled { return true }
        let ns = self as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// 面向用户的友好错误文案。
    var twinUserMessage: String {
        if let bili = self as? BiliError, !bili.message.isEmpty {
            return bili.message
        }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "当前无网络连接，请检查网络后重试"
            case .timedOut:
                return "请求超时，请稍后重试"
            case .networkConnectionLost:
                return "网络连接中断，请重试"
            case .cannotFindHost, .cannotConnectToHost:
                return "无法连接到服务器，请检查网络或代理设置"
            default:
                break
            }
        }
        return localizedDescription
    }
}
