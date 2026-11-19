import Foundation
import Darwin

/// Length-prefixed JSON, one request/reply per connection. The directory and socket
/// are private to this user; both ends also verify the peer's effective UID.
public enum AutomationSocket {
    public static var directory: String { NSHomeDirectory() + "/Library/Application Support/Clarity" }
    public static var path: String { directory + "/automation.sock" }
    public static let maximumFrame = 65536
    private static let frameTimeout: TimeInterval = 25

    public static func prepareDirectory() throws {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR else { throw CommandError("Unsafe automation directory") }
        guard chmod(directory, 0o700) == 0 else { throw systemError("chmod") }
    }
    public static func address() throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw CommandError("Automation socket path is too long") }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
    public static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw systemError("socket") }
        configure(fd)
        return fd
    }
    public static func configure(_ fd: Int32) {
        // Darwin accept() inherits O_NONBLOCK from the listener. Client framing
        // uses blocking reads with timeouts; otherwise a read before the request
        // arrives fails with EAGAIN and randomly disconnects healthy clients.
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var timeout = timeval(tv_sec: 25, tv_usec: 0), one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    public static func verifyPeer(_ fd: Int32) throws {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { throw CommandError("Automation peer belongs to a different user") }
    }
    public static func connectToApp() throws -> Int32 {
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else { throw CommandError("App unavailable or automation directory is not private") }
        let fd = try makeSocket()
        do {
            // A full listen backlog must not block the CLI's readiness loop.
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw systemError("fcntl") }
            var address = try address()
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            if result != 0 {
                guard errno == EINPROGRESS else { throw systemError("connect") }
                try waitFor(fd, events: Int16(POLLOUT), deadline: ProcessInfo.processInfo.systemUptime + 1)
                var error: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { throw CommandError("Automation connection failed") }
            }
            configure(fd)
            try verifyPeer(fd)
            return fd
        } catch { close(fd); throw error }
    }
    public static func send<T: Encodable>(_ value: T, to fd: Int32) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= maximumFrame else { throw CommandError("Automation message is too large") }
        var length = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(data)
        let deadline = ProcessInfo.processInfo.systemUptime + frameTimeout
        try frame.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try waitFor(fd, events: Int16(POLLOUT), deadline: deadline)
                let count = Darwin.send(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, MSG_DONTWAIT)
                if count < 0 && [EINTR, EAGAIN].contains(errno) { continue }
                guard count > 0 else { throw systemError("write") }
                offset += count
            }
        }
    }
    public static func receive<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + frameTimeout
        let header = try read(4, from: fd, deadline: deadline)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= maximumFrame else { throw CommandError("Invalid automation frame length") }
        return try JSONDecoder().decode(type, from: read(length, from: fd, deadline: deadline))
    }
    private static func read(_ length: Int, from fd: Int32, deadline: TimeInterval) throws -> Data {
        var data = Data(count: length)
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < length {
                try waitFor(fd, events: Int16(POLLIN), deadline: deadline)
                let count = Darwin.recv(fd, buffer.baseAddress!.advanced(by: offset), length - offset, MSG_DONTWAIT)
                if count < 0 && [EINTR, EAGAIN].contains(errno) { continue }
                guard count > 0 else { throw CommandError(count == 0 ? "App disconnected" : "Automation read timed out or failed") }
                offset += count
            }
        }
        return data
    }
    private static func waitFor(_ fd: Int32, events: Int16, deadline: TimeInterval) throws {
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw CommandError("Automation frame timed out") }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, Int32(min(remaining * 1000 + 1, 25_000)))
            if result < 0 && errno == EINTR { continue }
            guard result > 0 else { throw CommandError("Automation frame timed out or failed") }
            guard descriptor.revents & Int16(POLLNVAL) == 0 else { throw CommandError("Automation connection closed") }
            return // recv/send reports EOF or a socket error, including POLLHUP.
        }
    }
    public static func systemError(_ operation: String) -> CommandError { CommandError("\(operation): \(String(cString: strerror(errno)))") }
}
