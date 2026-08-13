import Foundation

/// Where Antigravity's local language server is listening, and the CSRF token
/// needed to talk to it.
struct AntigravityServiceEndpoint: Hashable, Sendable {
    let port: Int
    let csrfToken: String
}

/// Discovers and calls Antigravity's local `GetUserStatus` RPC.
///
/// # Why this shape
///
/// Antigravity publishes no usage on disk. Its own panel reads a Connect RPC on
/// a **loopback-only** HTTPS server run by the bundled `language_server`:
///
/// ```
/// POST https://127.0.0.1:<port>/exa.language_server_pb.LanguageServerService/GetUserStatus
/// x-codeium-csrf-token: <token>
/// ```
///
/// Neither the port nor the token is written to a config file. The process is
/// launched with `--https_server_port 0`, so the port is assigned at runtime and
/// has to be read from the live socket, while `--csrf_token` is on the command
/// line. Both are discovered by inspecting the user's own process, the same way
/// ``ClaudeProcessMetadataParser`` already reads Claude's runtime flags.
///
/// Nothing leaves the machine: every request targets 127.0.0.1.
struct AntigravityLocalService: Sendable {
    /// Shells out for process and socket inspection. Injectable for tests.
    let processList: @Sendable () -> String
    let listeningPorts: @Sendable (Int) -> String
    let session: URLSession

    static let rpcPath = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
    /// The per-window quota split its own usage panel reads.
    static let quotaSummaryPath =
        "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    static let csrfHeader = "x-codeium-csrf-token"

    init(
        processList: @escaping @Sendable () -> String = AntigravityLocalService.readProcessList,
        listeningPorts: @escaping @Sendable (Int) -> String = AntigravityLocalService.readListeningPorts,
        session: URLSession? = nil
    ) {
        self.processList = processList
        self.listeningPorts = listeningPorts
        self.session = session ?? URLSession(
            configuration: .ephemeral,
            delegate: LoopbackTrustDelegate(),
            delegateQueue: nil
        )
    }

    // MARK: - Discovery

    /// Extracts the language server's pid and CSRF token from a `ps` listing.
    ///
    /// Matches only Antigravity's own bundled binary, so no other process on the
    /// machine is ever inspected or contacted.
    static func parseProcess(_ processList: String) -> (pid: Int, csrfToken: String)? {
        for rawLine in processList.split(separator: "\n") {
            let line = String(rawLine)
            guard line.contains("Antigravity.app"),
                  line.contains("language_server"),
                  let token = flagValue("--csrf_token", in: line),
                  let space = line.trimmingCharacters(in: .whitespaces)
                    .firstIndex(where: \.isWhitespace) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let pid = Int(trimmed[..<space]) else { continue }
            return (pid, token)
        }
        return nil
    }

    static func flagValue(_ flag: String, in command: String) -> String? {
        let parts = command.split(separator: " ", omittingEmptySubsequences: true)
        guard let index = parts.firstIndex(of: Substring(flag)),
              index + 1 < parts.count else { return nil }
        let value = String(parts[index + 1])
        return value.hasPrefix("--") || value.isEmpty ? nil : value
    }

    /// Ports from an `lsof` listing, newest first is not meaningful here — the
    /// caller tries each until one answers.
    static func parsePorts(_ lsofOutput: String) -> [Int] {
        var ports: [Int] = []
        for line in lsofOutput.split(separator: "\n") {
            guard let range = line.range(of: "127.0.0.1:") else { continue }
            let tail = line[range.upperBound...].prefix { $0.isNumber }
            if let port = Int(tail), !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    func discoverEndpoints() -> [AntigravityServiceEndpoint] {
        guard let process = Self.parseProcess(processList()) else { return [] }
        return Self.parsePorts(listeningPorts(process.pid)).map {
            AntigravityServiceEndpoint(port: $0, csrfToken: process.csrfToken)
        }
    }

    // MARK: - Call

    /// Fetches the quota snapshot, or `nil` when Antigravity is not running or
    /// the RPC does not answer.
    ///
    /// Two ports listen — the HTTPS RPC and an HTTP web port — and only one
    /// answers this path, so each is tried in turn.
    func fetchQuotaSnapshot(at now: Date = Date()) async -> ProviderQuotaSnapshot? {
        for endpoint in discoverEndpoints() {
            guard let summary: AntigravityQuotaSummaryResponse = await post(
                path: Self.quotaSummaryPath,
                to: endpoint
            ) else { continue }
            // The plan name lives on the other RPC; without it the row simply
            // shows no plan rather than a guessed one.
            let status: AntigravityUserStatusResponse? = await post(
                path: Self.rpcPath,
                to: endpoint
            )
            return AntigravityQuotaMapper.snapshot(
                from: summary,
                plan: AntigravityQuotaMapper.planName(from: status?.userStatus),
                observedAt: now
            )
        }
        return nil
    }

    func fetchUserStatus(
        from endpoint: AntigravityServiceEndpoint
    ) async -> AntigravityUserStatusResponse? {
        await post(path: Self.rpcPath, to: endpoint)
    }

    private func post<T: Decodable>(
        path: String,
        to endpoint: AntigravityServiceEndpoint
    ) async -> T? {
        guard let url = URL(string: "https://127.0.0.1:\(endpoint.port)\(path)") else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(endpoint.csrfToken, forHTTPHeaderField: Self.csrfHeader)
        request.httpBody = Data("{}".utf8)

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Shell helpers

    static let readProcessList: @Sendable () -> String = {
        ProcessOutputReader.read(
            executableURL: URL(fileURLWithPath: "/bin/ps"),
            arguments: ["-axo", "pid=,command="]
        )
    }

    static let readListeningPorts: @Sendable (Int) -> String = { pid in
        ProcessOutputReader.read(
            executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"),
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", String(pid)]
        )
    }
}

/// Accepts the language server's self-signed certificate **only** for loopback.
///
/// The server is a local sidecar with a generated certificate, so there is no
/// chain to validate. The exception is scoped to 127.0.0.1 so it can never
/// weaken a request to anything else.
private final class LoopbackTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              host == "127.0.0.1" || host == "localhost",
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
