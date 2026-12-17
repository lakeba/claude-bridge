import Foundation
import Darwin

public struct SocketError: Error, CustomStringConvertible {
    public let description: String
    init(_ what: String, _ code: Int32 = errno) {
        description = "\(what): \(String(cString: strerror(code)))"
    }
    init(message: String) { description = message }
}

private func makeAddress(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count < capacity else {
        throw SocketError(message: "socket path too long (\(bytes.count) bytes, max \(capacity - 1)): \(path)")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return addr
}

private func setTimeout(_ fd: Int32, _ option: Int32, seconds: Int) {
    var tv = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, option, &tv, socklen_t(MemoryLayout<timeval>.size))
}

private func noSigPipe(_ fd: Int32) {
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

/// Sends newline-terminated lines to a peer's inbox socket and closes the connection.
public enum UnixSocketClient {
    /// Connects and closes at once, the way Claude Code checks that a peer is alive. Sends nothing.
    public static func probe(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = try? makeAddress(path) else { return false }
        defer { close(fd) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return rc == 0
    }

    public static func send(_ lines: [Data], to path: String, timeout: Int = 5) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        defer { close(fd) }
        noSigPipe(fd)
        setTimeout(fd, SO_SNDTIMEO, seconds: timeout)
        var addr = try makeAddress(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw SocketError("connect \(path)") }
        for line in lines {
            var payload = line
            payload.append(0x0A)
            try payload.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw SocketError("write \(path)")
                    }
                    offset += n
                }
            }
        }
    }
}

/// A listening Unix socket. Each accepted connection is read line by line on its own thread.
public final class UnixSocketListener: @unchecked Sendable {
    public let path: String
    private let fd: Int32
    private let maxLineBytes: Int
    private let lock = NSLock()
    private var running = true

    public init(path: String, maxLineBytes: Int) throws {
        self.path = path
        self.maxLineBytes = maxLineBytes
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        var addr = try makeAddress(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { let e = SocketError("bind \(path)"); close(fd); throw e }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else { let e = SocketError("listen"); close(fd); unlink(path); throw e }
        self.fd = fd
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Starts accepting. `onLine` is called on a connection thread for every complete line.
    public func start(onLine: @escaping @Sendable (Data) -> Void) {
        let thread = Thread { [self] in
            while isRunning {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 500)
                guard ready > 0, isRunning else { continue }
                let conn = accept(fd, nil, nil)
                guard conn >= 0 else { continue }
                let reader = Thread { [maxLineBytes] in
                    UnixSocketListener.readLines(conn, maxLineBytes: maxLineBytes, onLine: onLine)
                }
                reader.name = "ClaudeBridge.connection"
                reader.start()
            }
        }
        thread.name = "ClaudeBridge.accept"
        thread.start()
    }

    private static func readLines(_ conn: Int32, maxLineBytes: Int, onLine: (Data) -> Void) {
        defer { close(conn) }
        noSigPipe(conn)
        // Claude Code closes idle connections after 30 s; do the same.
        setTimeout(conn, SO_RCVTIMEO, seconds: 30)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(conn, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { onLine(Data(line)) }
            }
            if buffer.count > maxLineBytes { return }   // oversized line: drop the connection
        }
    }

    public func stop() {
        lock.lock(); running = false; lock.unlock()
        close(fd)
        unlink(path)
    }
}
