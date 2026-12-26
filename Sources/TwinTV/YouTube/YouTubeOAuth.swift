import AppKit
import CryptoKit
import Foundation
import Network

/// Desktop OAuth uses the system browser, a one-use loopback redirect and PKCE.
/// Only the user's own Google Cloud desktop client can be configured.
enum YouTubeOAuth {
    static let scope = "https://www.googleapis.com/auth/youtube.readonly"

    struct Client: Codable, Sendable {
        let client_id: String
        let client_secret: String?

        static func parse(_ data: Data) throws -> Client {
            struct Desktop: Decodable { let installed: Client }
            guard data.count <= 64 * 1024,
                  let client = try? JSONDecoder().decode(Desktop.self, from: data).installed,
                  client.client_id.hasSuffix(".apps.googleusercontent.com"), client.client_id.count < 320,
                  client.client_id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }) else {
                throw Failure.invalidConfiguration
            }
            return client
        }
    }

    struct Grant: Codable, Sendable {
        let client: Client
        let channelID: String
        let access: String
        let refresh: String
        let expires: Date
    }

    struct Token: Decodable, Sendable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?

        func grant(client: Client, channelID: String, previous: String = "") -> Grant {
            Grant(client: client, channelID: channelID, access: access_token,
                  refresh: refresh_token ?? previous, expires: Date().addingTimeInterval(TimeInterval(expires_in)))
        }
    }

    enum Failure: LocalizedError, Equatable {
        case cancelled, expired, invalidConfiguration, unavailable, denied, timeout, noChannel
        var errorDescription: String? {
            switch self {
            case .cancelled: "已取消 Google 授权。"
            case .expired: "Google 授权已过期，请重新连接。"
            case .invalidConfiguration: "请选择已启用 YouTube Data API v3 的桌面应用 OAuth 客户端 JSON 文件。"
            case .unavailable: "无法完成 Google 授权。请检查网络和 Google Cloud 客户端设置。"
            case .denied: "未授予 YouTube 只读权限。请重试或继续使用公开频道。"
            case .timeout: "等待授权超时，请重新连接。"
            case .noChannel: "未找到此账号的 YouTube 频道，请在官网确认后重试。"
            }
        }
    }

    static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    struct Authorization: Sendable {
        let client: Client
        let state = UUID().uuidString
        let verifier = base64URL(Data((0..<48).map { _ in UInt8.random(in: 0...255) }))

        func redirect(port: UInt16) -> String { "http://127.0.0.1:\(port)/" }

        func url(port: UInt16) -> URL? {
            var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
            parts?.queryItems = [
                .init(name: "client_id", value: client.client_id),
                .init(name: "redirect_uri", value: redirect(port: port)),
                .init(name: "response_type", value: "code"), .init(name: "scope", value: scope),
                .init(name: "state", value: state), .init(name: "access_type", value: "offline"),
                .init(name: "prompt", value: "select_account consent"), .init(name: "code_challenge_method", value: "S256"),
                .init(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
            ]
            return parts?.url
        }

        /// Ignore unrelated browser traffic (including favicon requests and stale redirects).
        func response(request: String, port: UInt16) -> Result<String, Failure>? {
            let lines = request.components(separatedBy: "\r\n")
            guard let first = lines.first, first.hasPrefix("GET /?"), lines.contains(where: {
                $0.lowercased() == "host: 127.0.0.1:\(port)"
            }) else { return nil }
            let fields = first.split(separator: " ")
            guard fields.count == 3, let parts = URLComponents(string: String(fields[1])),
                  let query = parts.queryItems, query.filter({ $0.name == "state" }).map(\.value) == [state] else { return nil }
            if query.contains(where: { $0.name == "error" }) { return .failure(.denied) }
            let codes = query.filter { $0.name == "code" }.compactMap(\.value)
            guard codes.count == 1, let code = codes.first, !code.isEmpty else { return nil }
            return .success(code)
        }
    }

    static func requestToken(_ client: Client, parameters: [(String, String)]) async throws -> Token {
        var fields = parameters + [("client_id", client.client_id)]
        if let secret = client.client_secret { fields.append(("client_secret", secret)) }
        let result = try await form("token", fields)
        guard result.1.statusCode == 200 else {
            struct ErrorResponse: Decodable { let error: String }
            if (try? JSONDecoder().decode(ErrorResponse.self, from: result.0))?.error == "invalid_grant" {
                throw Failure.expired
            }
            throw Failure.unavailable
        }
        guard let token = try? JSONDecoder().decode(Token.self, from: result.0),
              !token.access_token.isEmpty, token.expires_in > 0 else { throw Failure.unavailable }
        if let permissions = token.scope, !permissions.split(separator: " ").contains(Substring(scope)) { throw Failure.denied }
        return token
    }

    static func refresh(_ grant: Grant) async throws -> Grant {
        guard !grant.refresh.isEmpty else { throw Failure.expired }
        let token = try await requestToken(grant.client, parameters: [
            ("grant_type", "refresh_token"), ("refresh_token", grant.refresh)
        ])
        return token.grant(client: grant.client, channelID: grant.channelID, previous: grant.refresh)
    }

    static func revoke(_ grant: Grant) async throws {
        let token = grant.refresh.isEmpty ? grant.access : grant.refresh
        let result = try await form("revoke", [("token", token)])
        guard result.1.statusCode == 200 else { throw Failure.unavailable }
    }

    private static func form(_ operation: String, _ values: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/\(operation)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(WBI.encodeQuery(values).utf8)
        return try await NetClient.response(request, on: NetClient.authenticated, retry: .none)
    }
}

@MainActor
final class GoogleAuthorizationSession {
    private let authorization: YouTubeOAuth.Authorization
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var redirect: CheckedContinuation<String, Error>?
    private var port: UInt16 = 0
    private var timeout: Task<Void, Never>?
    private let open: (URL) -> Bool

    init(client: YouTubeOAuth.Client, open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        authorization = .init(client: client)
        self.open = open
    }

    func signIn() async throws -> YouTubeOAuth.Grant {
        let code = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                redirect = continuation
                do { try listen() } catch { finish(.failure(YouTubeOAuth.Failure.unavailable)) }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
        try Task.checkCancellation()
        let token = try await YouTubeOAuth.requestToken(authorization.client, parameters: [
            ("code", code), ("code_verifier", authorization.verifier), ("grant_type", "authorization_code"),
            ("redirect_uri", authorization.redirect(port: port))
        ])
        let id = try await YouTubeDataClient.myChannel(access: token.access_token)
        return token.grant(client: authorization.client, channelID: id)
    }

    private func listen() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        self.listener = server
        server.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.redirect != nil else { return }
                switch state {
                case .ready:
                    guard self.port == 0 else { return }
                    guard let port = self.listener?.port?.rawValue,
                          let url = self.authorization.url(port: port) else {
                        self.finish(.failure(YouTubeOAuth.Failure.unavailable))
                        return
                    }
                    self.port = port
                    if !self.open(url) { self.finish(.failure(YouTubeOAuth.Failure.unavailable)) }
                case .failed: self.finish(.failure(YouTubeOAuth.Failure.unavailable))
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.redirect != nil, self.connections.count < 8 else { connection.cancel(); return }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receive(connection, buffer: Data())
            }
        }
        server.start(queue: .main)
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.finish(.failure(YouTubeOAuth.Failure.timeout))
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, ended, error in
            Task { @MainActor in
                guard let self, self.redirect != nil else { connection.cancel(); return }
                let bytes = buffer + (data ?? Data())
                if bytes.count < 16384, error == nil, !ended, bytes.range(of: Data("\r\n\r\n".utf8)) == nil {
                    self.receive(connection, buffer: bytes)
                    return
                }
                self.connections.removeValue(forKey: ObjectIdentifier(connection))
                let result = self.authorization.response(request: String(decoding: bytes, as: UTF8.self), port: self.port)
                let text = result == nil ? "Invalid request" : "已收到授权结果，请回到 TwinTV。你可以关闭此页面。"
                let status = result == nil ? "400 Bad Request" : "200 OK"
                let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                if let result { self.finish(result.mapError { $0 as Error }) }
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        let completion = redirect
        redirect = nil
        completion?.resume(with: result)
    }
}
