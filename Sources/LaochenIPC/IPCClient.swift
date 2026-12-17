import Darwin
import Foundation

/// Blocking client for the local host. One request per connection.
public enum IPCClient {
    public static func send(_ request: IPCRequest, socketURL: URL = IPCPaths.socketURL,
                            timeout: TimeInterval = 120) throws -> IPCResponse {
        let fd = try connectSocket(socketURL)
        defer { close(fd) }
        Sock.setTimeout(fd, seconds: timeout)
        let encoder = JSONEncoder()
        var line = try encoder.encode(request)
        line.append(0x0A)
        try Sock.writeAll(fd, line)
        guard let data = try LineReader(fd: fd).next() else {
            throw IPCTransportError.badResponse("the host closed the connection without answering")
        }
        do { return try JSONDecoder().decode(IPCResponse.self, from: data) }
        catch { throw IPCTransportError.badResponse("\(error)") }
    }

    /// True when a host answers `ping` on the socket.
    public static func isServing(socketURL: URL = IPCPaths.socketURL, timeout: TimeInterval = 2) -> Bool {
        guard let response = try? send(IPCRequest(method: "ping"), socketURL: socketURL, timeout: timeout) else { return false }
        return response.ok
    }

    private static func connectSocket(_ url: URL) throws -> Int32 {
        let fd = try Sock.makeSocket()
        let rc = try Sock.withAddress(url.path) { addr, len in connect(fd, addr, len) }
        guard rc == 0 else {
            let err = errno
            close(fd)
            if err == ENOENT || err == ECONNREFUSED { throw IPCTransportError.notRunning }
            throw IPCTransportError.io("connect(): \(String(cString: strerror(err)))")
        }
        return fd
    }
}
