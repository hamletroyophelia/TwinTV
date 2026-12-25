import Foundation

/// 统一错误分类，供网络层、接口层与界面层做重试决策和用户提示归一化。
enum TwinErrorCategory: Sendable, Equatable {
    case cancelled
    case offline
    case timeout
    case network
    case rateLimited
    case authRequired
    case forbidden
    case notFound
    case serverError
    case other
}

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

    /// 归一化错误分类。
    var twinErrorCategory: TwinErrorCategory {
        if isCancellation { return .cancelled }
        if let bili = self as? BiliError {
            switch bili.code {
            case 429, -352, -412:
                return .rateLimited
            case -101, 401:
                return .authRequired
            case 403, -403:
                return .forbidden
            case 404, -404:
                return .notFound
            case 500...599, -599 ... -500:
                return .serverError
            default:
                return .other
            }
        }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return .offline
            case .timedOut:
                return .timeout
            case .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .network
            default:
                return .other
            }
        }
        return .other
    }

    /// 面向用户的友好错误文案。
    var twinUserMessage: String {
        if let bili = self as? BiliError {
            switch bili.code {
            case 429, -352, -412:
                return "请求过于频繁或触发风控限制，请稍后重试或刷新登录状态"
            case -101, 401:
                if bili.message.isEmpty || Self.isTechnicalMessage(bili.message) {
                    return "需要登录账号后才能继续，请在设置中登录"
                }
                return bili.message
            case 500...599, -599 ... -500:
                return "服务端临时故障（\(abs(bili.code))），请稍后重试"
            case 403, -403:
                if bili.message.isEmpty || Self.isTechnicalMessage(bili.message) {
                    return "暂无访问权限或请求被拒绝（403）"
                }
                return bili.message
            case 404, -404:
                if bili.message.isEmpty || Self.isTechnicalMessage(bili.message) {
                    return "请求的内容不存在或已下架（404）"
                }
                return bili.message
            default:
                if !bili.message.isEmpty {
                    return bili.message
                }
            }
        }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return "当前无网络连接，请检查网络后重试"
            case .timedOut:
                return "请求超时，请稍后重试"
            case .networkConnectionLost:
                return "网络连接中断，请重试"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "无法连接到服务器，请检查网络或代理设置"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return "安全连接失败，请检查系统时间或代理证书设置"
            default:
                break
            }
        }
        return localizedDescription
    }

    /// 判断错误文案是否为原始英文/技术串（如 `Network error. [Status code: 401 ]`、`no login`、`Api error.`），
    /// 这类文案应替换为面向用户的中文说明。
    private static func isTechnicalMessage(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.hasPrefix("Network error") || trimmed.hasPrefix("Api error") { return true }
        // 纯 ASCII 文案（英文/数字错误码）统一替换为中文友好提示；已有中文提示保持原意。
        return trimmed.unicodeScalars.allSatisfy(\.isASCII)
    }
}
