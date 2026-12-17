import Darwin
import Foundation

/// Local-only Unix domain socket server. The handler is async so the host can hop to its main actor.
public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse

    private let socketURL: URL
    private let handler: Handler
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false

    public init(socketURL: URL = IPCPaths.socketURL, handler: @escaping Handler) {
        self.socketURL = socketURL
        self.handler = handler
    }

    /// Binds the socket (mode 0600) and starts accepting on a background thread.
    /// Throws `IPCTransportError.io` if another host already owns the socket.
    public func start() throws {
        try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if IPCClient.isServing(socketURL: socketURL, timeout: 1) {
            throw IPCTransportError.io("another laochen host is already running")
        }
        unlink(socketURL.path)
        let fd = try Sock.makeSocket()
        let rc = try Sock.withAddress(socketURL.path) { addr, len in bind(fd, addr, len) }
        guard rc == 0 else {
            let msg = String(cString: strerror(errno))
            close(fd)
            throw IPCTransportError.io("bind(): \(msg)")
        }
        chmod(socketURL.path, 0o600)
        guard listen(fd, 16) == 0 else {
            let msg = String(cString: strerror(errno))
            close(fd)
            throw IPCTransportError.io("listen(): \(msg)")
        }
        lock.lock()
        listenFD = fd
        running = true
        lock.unlock()
        let thread = Thread { [self] in acceptLoop(fd) }
        thread.name = "laochen.ipc.accept"
        thread.start()
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        guard wasRunning else { return }
        close(fd)
        unlink(socketURL.path)
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func acceptLoop(_ fd: Int32) {
        while isRunning {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 200)
            guard ready > 0 else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { continue }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let thread = Thread { [self] in serve(client) }
            thread.name = "laochen.ipc.connection"
            thread.start()
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        let reader = LineReader(fd: fd)
        while let line = try? reader.next() {
            let response: IPCResponse
            if let request = try? JSONDecoder().decode(IPCRequest.self, from: line) {
                response = respond(to: request)
            } else {
                response = IPCResponse(id: "", error: IPCError(code: "invalid_request", message: "Request is not valid JSON of the expected shape."))
            }
            guard var out = try? JSONEncoder().encode(response) else { return }
            out.append(0x0A)
            if (try? Sock.writeAll(fd, out)) == nil { return }
        }
    }

    /// Runs the async handler and blocks this connection thread until it finishes.
    private func respond(to request: IPCRequest) -> IPCResponse {
        final class Box: @unchecked Sendable { var value: IPCResponse? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let handler = self.handler
        Task {
            box.value = await handler(request)
            done.signal()
        }
        done.wait()
        return box.value ?? IPCResponse(id: request.id, error: IPCError(code: "internal_error", message: "No response."))
    }
}
