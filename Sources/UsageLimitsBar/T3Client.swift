import Foundation
import Darwin

enum FetchError: Error {
    case notRunning
    case unauthorized
    case failed(String)

    var footerText: String {
        switch self {
        case .notRunning: return "T3 Code is not running"
        case .unauthorized: return "T3 Code refused the read-only session"
        case .failed: return "Couldn't read T3 Code"
        }
    }
}

/// Reads usage limits from T3 Code's own local server, read-only.
///
/// 1. `~/.t3/userdata/server-runtime.json` gives the origin (re-read every fetch; the port can change).
/// 2. `POST /api/auth/websocket-ticket` with a bearer session token returns a short-lived, signed ticket.
/// 3. `ws://…/ws?orchestrationProtocol=2&wsTicket=…`, one Effect-RPC request `server.getConfig`
///    (needs only the `orchestration:read` scope), read the `Exit` reply, close.
///
/// The bearer token is a session minted with T3's own CLI with only `orchestration:read`, stored 0600
/// in our Application Support folder. It is never logged.
final class T3Client {
    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("usage-limits-bar", isDirectory: true)
    }()
    private static let tokenFile = supportDir.appendingPathComponent("t3-session-token")
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    private var lastMintAttempt: Date?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    func fetch() async throws -> [Account] {
        let origin = try Self.serverOrigin()
        do {
            return try await fetch(origin: origin, token: try tokenOrMint())
        } catch FetchError.unauthorized {
            // Token expired or was revoked: mint a fresh one (at most every 10 minutes) and retry once.
            return try await fetch(origin: origin, token: try mintToken())
        }
    }

    private func fetch(origin: URL, token: String) async throws -> [Account] {
        let ticket = try await webSocketTicket(origin: origin, token: token)
        let config = try await getConfig(origin: origin, ticket: ticket)
        return T3ConfigParser.accounts(fromConfig: config)
    }

    // MARK: Server discovery

    static func serverOrigin() throws -> URL {
        let file = home.appendingPathComponent(".t3/userdata/server-runtime.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw FetchError.notRunning }
        if let pid = (json["pid"] as? NSNumber)?.int32Value, pid > 0, kill(pid, 0) != 0, errno == ESRCH {
            throw FetchError.notRunning
        }
        if let origin = json["origin"] as? String, let url = URL(string: origin) { return url }
        if let host = json["host"] as? String, let port = (json["port"] as? NSNumber)?.intValue,
           let url = URL(string: "http://\(host):\(port)") { return url }
        throw FetchError.notRunning
    }

    // MARK: HTTP ticket

    private func webSocketTicket(origin: URL, token: String) async throws -> String {
        var req = URLRequest(url: origin.appendingPathComponent("api/auth/websocket-ticket"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw Self.isConnectionRefused(error) ? FetchError.notRunning : FetchError.failed("ticket: \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw FetchError.unauthorized }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ticket = json["ticket"] as? String
        else { throw FetchError.failed("ticket: HTTP \(status)") }
        return ticket
    }

    // MARK: WebSocket RPC

    private func getConfig(origin: URL, ticket: String) async throws -> [String: Any] {
        var comps = URLComponents(url: origin.appendingPathComponent("ws"), resolvingAgainstBaseURL: false)!
        comps.scheme = origin.scheme == "https" ? "wss" : "ws"
        comps.queryItems = [
            URLQueryItem(name: "orchestrationProtocol", value: "2"),
            URLQueryItem(name: "wsTicket", value: ticket),
        ]
        // URLComponents leaves '+' and '=' alone in queries; encode them so the ticket survives.
        comps.percentEncodedQuery = comps.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = comps.url else { throw FetchError.failed("bad ws url") }

        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 128 * 1024 * 1024 // the config reply is a few MB (model lists, skills)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let requestId = String(Int.random(in: 1...999_999))
        let request: [String: Any] = ["_tag": "Request", "id": requestId, "tag": "server.getConfig", "payload": [:], "headers": []]
        let body = String(data: try JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
        do {
            try await task.send(.string(body))
        } catch {
            throw Self.isConnectionRefused(error) ? FetchError.notRunning : FetchError.failed("ws send: \(error.localizedDescription)")
        }

        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask {
                while true {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: continue
                    }
                    guard let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          msg["_tag"] as? String == "Exit",
                          msg["requestId"] as? String == requestId
                    else { continue } // pings, other frames
                    let exit = msg["exit"] as? [String: Any]
                    if exit?["_tag"] as? String == "Success", let value = exit?["value"] as? [String: Any] {
                        return value
                    }
                    throw FetchError.failed("server.getConfig did not succeed")
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 20_000_000_000)
                throw FetchError.failed("timed out")
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    // MARK: Session token

    private func tokenOrMint() throws -> String {
        if let data = try? Data(contentsOf: Self.tokenFile),
           let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty {
            return token
        }
        return try mintToken()
    }

    /// Mints a read-only (`orchestration:read`) bearer session with T3's own CLI.
    /// This is the only write this app causes in T3: one row in T3's auth sessions, labelled
    /// "usage-limits-bar", revocable with `t3 auth session revoke`.
    private func mintToken() throws -> String {
        if let last = lastMintAttempt, Date().timeIntervalSince(last) < 600 { throw FetchError.unauthorized }
        lastMintAttempt = Date()

        let cli = ProcessInfo.processInfo.environment["T3CODE_CLI_PATH"].map { URL(fileURLWithPath: $0) }
            ?? Self.home.appendingPathComponent(".t3/bin/t3")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { throw FetchError.failed("t3 CLI not found") }

        let process = Process()
        process.executableURL = cli
        process.arguments = ["auth", "session", "issue",
                             "--scope", "orchestration:read",
                             "--label", "usage-limits-bar",
                             "--subject", "usage-limits-bar",
                             "--ttl", "90d",
                             "--token-only"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty, !token.contains(" ")
        else { throw FetchError.failed("could not mint a T3 session") }

        try FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: Self.tokenFile.path, contents: Data(token.utf8),
                                       attributes: [.posixPermissions: 0o600])
        return token
    }

    private static func isConnectionRefused(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain,
           [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost].contains(ns.code) {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ECONNREFUSED) { return true }
        return false
    }
}
