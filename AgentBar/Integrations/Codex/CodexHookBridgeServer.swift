import Foundation
import Darwin
import os.log

/// Private newline-delimited Unix socket used only by the installed Codex hook
/// launcher. The socket is owner-only and accepts at most one bounded JSON hook
/// input per connection.
final class CodexHookBridgeServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (CodexHookInput) async -> String?

    static let maximumRequestBytes = 1_048_576

    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.agentbar.app",
        category: "CodexHookBridge"
    )
    private let socketPath: String
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.agentbar.codex-hook-bridge")
    private let requestHandler: RequestHandler

    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int32: DispatchSourceRead] = [:]
    private var buffers: [Int32: Data] = [:]
    private var processing: Set<Int32> = []

    init(
        socketPath: String? = nil,
        fileManager: FileManager = .default,
        requestHandler: @escaping RequestHandler
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        self.socketPath = socketPath ?? "\(home)/.agentbar/codex-hooks.sock"
        self.fileManager = fileManager
        self.requestHandler = requestHandler
    }

    func start() {
        queue.sync { startOnQueue() }
    }

    func stop() {
        queue.sync { stopOnQueue() }
    }

    private func startOnQueue() {
        stopOnQueue()
        let directory = (socketPath as NSString).deletingLastPathComponent
        do {
            try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: socketPath) {
                try fileManager.removeItem(atPath: socketPath)
            }
        } catch {
            logger.error("Could not prepare Codex hook socket: \(error.localizedDescription, privacy: .public)")
            return
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { destination in
                for (index, byte) in pathBytes.enumerated() {
                    destination[index] = byte
                }
            }
        }

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            try? fileManager.removeItem(atPath: socketPath)
            return
        }
        _ = chmod(socketPath, S_IRUSR | S_IWUSR)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        serverFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClient() }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
    }

    private func stopOnQueue() {
        for source in clients.values { source.cancel() }
        clients.removeAll()
        buffers.removeAll()
        processing.removeAll()

        if let acceptSource {
            self.acceptSource = nil
            serverFD = -1
            acceptSource.cancel()
        } else if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        if fileManager.fileExists(atPath: socketPath) {
            try? fileManager.removeItem(atPath: socketPath)
        }
    }

    private func acceptClient() {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        buffers[fd] = Data()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readClient(fd) }
        source.setCancelHandler { close(fd) }
        clients[fd] = source
        source.resume()
    }

    private func readClient(_ fd: Int32) {
        guard !processing.contains(fd) else { return }
        var bytes = [UInt8](repeating: 0, count: 8_192)
        let count = read(fd, &bytes, bytes.count)
        if count > 0 {
            buffers[fd, default: Data()].append(contentsOf: bytes[..<count])
            guard let buffer = buffers[fd], buffer.count <= Self.maximumRequestBytes else {
                finishClient(fd, response: nil)
                return
            }
            guard let newline = buffer.firstIndex(of: 0x0A) else { return }
            let line = Data(buffer[..<newline])
            processing.insert(fd)
            guard let input = try? JSONDecoder().decode(CodexHookInput.self, from: line) else {
                finishClient(fd, response: nil)
                return
            }
            let handler = requestHandler
            Task { [weak self] in
                let response = await handler(input)
                self?.queue.async { [weak self] in
                    self?.finishClient(fd, response: response)
                }
            }
        } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) {
            finishClient(fd, response: nil)
        }
    }

    private func finishClient(_ fd: Int32, response: String?) {
        guard clients[fd] != nil else { return }
        var output = Data((response ?? "").utf8)
        output.append(0x0A)
        output.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if result <= 0 { break }
                written += result
            }
        }
        buffers.removeValue(forKey: fd)
        processing.remove(fd)
        clients.removeValue(forKey: fd)?.cancel()
    }
}

