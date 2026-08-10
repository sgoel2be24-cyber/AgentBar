import Foundation

enum CodexAppServerClientError: LocalizedError, Sendable {
    case binaryUnavailable(String)
    case processLaunchFailed(String)
    case processExited(Int32, String)
    case requestTimedOut(String)
    case malformedResponse
    case rpc(code: Int, message: String)
    case notRunning

    var errorDescription: String? {
        switch self {
        case .binaryUnavailable(let path): "Codex binary is not executable at \(path)."
        case .processLaunchFailed(let reason): "Could not start Codex App Server: \(reason)"
        case .processExited(let status, let detail):
            detail.isEmpty
                ? "Codex App Server exited with status \(status)."
                : "Codex App Server exited with status \(status): \(detail)"
        case .requestTimedOut(let method): "Codex App Server did not answer \(method) in time."
        case .malformedResponse: "Codex App Server returned a malformed response."
        case .rpc(_, let message): "Codex App Server: \(message)"
        case .notRunning: "Codex App Server is not running."
        }
    }
}

/// Persistent stdio JSONL client for the documented `codex app-server` surface.
/// It does not create, resume, or take ownership of threads. The observer calls
/// only read methods (`thread/list`, `account/rateLimits/read`).
actor CodexAppServerClient {
    private struct PendingRequest {
        let method: String
        let continuation: CheckedContinuation<CodexJSONValue, Error>
        let timeoutTask: Task<Void, Never>
    }

    private let binaryURL: URL
    private let requestTimeout: TimeInterval
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var nextRequestID = 1
    private var pending: [Int: PendingRequest] = [:]
    private(set) var initializeResult: CodexInitializeResult?

    init(binaryURL: URL, requestTimeout: TimeInterval = 12) {
        self.binaryURL = binaryURL
        self.requestTimeout = requestTimeout
    }

    func start() async throws {
        if process?.isRunning == true { return }
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw CodexAppServerClientError.binaryUnavailable(binaryURL.path)
        }

        resetTransportState()

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = binaryURL
        process.arguments = ["app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.receiveStdout(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.receiveStderr(data) }
        }
        process.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            Task { await self?.processDidTerminate(status: status) }
        }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            throw CodexAppServerClientError.processLaunchFailed(error.localizedDescription)
        }

        self.process = process
        stdinHandle = input.fileHandleForWriting
        stdoutHandle = output.fileHandleForReading
        stderrHandle = errors.fileHandleForReading

        do {
            let resultValue = try await requestWithoutStarting(
                method: "initialize",
                params: .object([
                    "clientInfo": .object([
                        "name": .string("agentbar_macos"),
                        "title": .string("AgentBar"),
                        "version": .string(Bundle.main.object(
                            forInfoDictionaryKey: "CFBundleShortVersionString"
                        ) as? String ?? "0.1.0")
                    ]),
                    "capabilities": .object([
                        "optOutNotificationMethods": .array([
                            .string("item/agentMessage/delta"),
                            .string("item/reasoning/summaryTextDelta"),
                            .string("item/reasoning/textDelta")
                        ])
                    ])
                ])
            )
            initializeResult = try CodexWireCodec.decodeResult(
                CodexInitializeResult.self,
                from: resultValue
            )
            try send(
                CodexRPCNotification(method: "initialized", params: .object([:]))
            )
        } catch {
            stop()
            throw error
        }
    }

    func request(method: String, params: CodexJSONValue? = nil) async throws -> CodexJSONValue {
        try await start()
        return try await requestWithoutStarting(method: method, params: params)
    }

    func stop() {
        let stoppedError = CodexAppServerClientError.notRunning
        failAllPending(with: stoppedError)

        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdinHandle?.close()
        if process?.isRunning == true {
            process?.terminate()
        }
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        initializeResult = nil
        stdoutBuffer.removeAll(keepingCapacity: false)
        stderrBuffer.removeAll(keepingCapacity: false)
    }

    private func requestWithoutStarting(
        method: String,
        params: CodexJSONValue?
    ) async throws -> CodexJSONValue {
        guard process?.isRunning == true else {
            throw CodexAppServerClientError.notRunning
        }

        let requestID = nextRequestID
        nextRequestID += 1

        return try await withCheckedThrowingContinuation { continuation in
            let timeoutNanoseconds = UInt64(max(requestTimeout, 0.1) * 1_000_000_000)
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard !Task.isCancelled else { return }
                await self?.timeout(requestID: requestID)
            }
            pending[requestID] = PendingRequest(
                method: method,
                continuation: continuation,
                timeoutTask: timeoutTask
            )

            do {
                try send(CodexRPCRequest(method: method, id: requestID, params: params))
            } catch {
                if let pendingRequest = pending.removeValue(forKey: requestID) {
                    pendingRequest.timeoutTask.cancel()
                    pendingRequest.continuation.resume(throwing: error)
                }
            }
        }
    }

    private func send(_ request: CodexRPCRequest) throws {
        guard let stdinHandle else { throw CodexAppServerClientError.notRunning }
        try stdinHandle.write(contentsOf: CodexWireCodec.encodeLine(request))
    }

    private func send(_ notification: CodexRPCNotification) throws {
        guard let stdinHandle else { throw CodexAppServerClientError.notRunning }
        try stdinHandle.write(contentsOf: CodexWireCodec.encodeLine(notification))
    }

    private func receiveStdout(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = Data(stdoutBuffer[..<newline])
            stdoutBuffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let message = try? CodexWireCodec.decodeMessage(from: line),
                  let requestID = message.id?.integerValue,
                  let pendingRequest = pending.removeValue(forKey: requestID) else {
                continue
            }

            pendingRequest.timeoutTask.cancel()
            if let error = message.error {
                pendingRequest.continuation.resume(
                    throwing: CodexAppServerClientError.rpc(code: error.code, message: error.message)
                )
            } else if let result = message.result {
                pendingRequest.continuation.resume(returning: result)
            } else {
                pendingRequest.continuation.resume(
                    throwing: CodexAppServerClientError.malformedResponse
                )
            }
        }
    }

    private func receiveStderr(_ data: Data) {
        // Keep diagnostics bounded. App-server can write warnings repeatedly.
        let maximumBytes = 16_384
        stderrBuffer.append(data)
        if stderrBuffer.count > maximumBytes {
            stderrBuffer = stderrBuffer.suffix(maximumBytes)
        }
    }

    private func timeout(requestID: Int) {
        guard let pendingRequest = pending.removeValue(forKey: requestID) else { return }
        pendingRequest.continuation.resume(
            throwing: CodexAppServerClientError.requestTimedOut(pendingRequest.method)
        )
    }

    private func processDidTerminate(status: Int32) {
        guard process != nil else { return }
        let detail = String(data: stderrBuffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        failAllPending(with: CodexAppServerClientError.processExited(status, detail))
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        initializeResult = nil
    }

    private func failAllPending(with error: Error) {
        let requests = pending.values
        pending.removeAll()
        for request in requests {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
    }

    private func resetTransportState() {
        stdoutBuffer.removeAll(keepingCapacity: false)
        stderrBuffer.removeAll(keepingCapacity: false)
        nextRequestID = 1
        initializeResult = nil
    }
}

