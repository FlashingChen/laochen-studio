import Darwin
import Foundation

public enum IPCTransportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Nothing is listening on the socket.
    case notRunning
    case timeout
    case io(String)
    case badResponse(String)

    public var description: String {
        switch self {
        case .notRunning: "The laochen host is not running."
        case .timeout: "Timed out waiting for the laochen host."
        case .io(let m): "Socket error: \(m)"
        case .badResponse(let m): "Bad response from host: \(m)"
        }
    }
}

enum Sock {
    static let maxLineBytes = 32 * 1024 * 1024

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw IPCTransportError.io("socket path is too long (\(bytes.count) bytes): \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        return try withUnsafePointer(to: &addr) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, length) }
        }
    }

    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCTransportError.io("socket(): \(String(cString: strerror(errno)))") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func setTimeout(_ fd: Int32, seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN { throw IPCTransportError.timeout }
                    throw IPCTransportError.io("write(): \(String(cString: strerror(errno)))")
                }
                offset += n
            }
        }
    }
}

/// Reads newline-delimited messages from a socket. Use from one thread only.
final class LineReader {
    private let fd: Int32
    private var buffer = Data()

    init(fd: Int32) { self.fd = fd }

    /// Next line without the newline, or nil on a clean end of stream.
    func next() throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if let idx = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<idx])
                buffer.removeSubrange(buffer.startIndex...idx)
                if line.isEmpty { continue }
                return line
            }
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { throw IPCTransportError.timeout }
                throw IPCTransportError.io("read(): \(String(cString: strerror(errno)))")
            }
            if n == 0 { return buffer.isEmpty ? nil : takeRemainder() }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > Sock.maxLineBytes { throw IPCTransportError.io("message too large") }
        }
    }

    private func takeRemainder() -> Data {
        defer { buffer.removeAll() }
        return buffer
    }
}
