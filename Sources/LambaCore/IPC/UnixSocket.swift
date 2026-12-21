import Darwin
import Foundation

public enum SocketError: Error, CustomStringConvertible, Equatable {
    case pathTooLong(String)
    case system(call: String, errno: Int32)
    case emptyResponse

    /// True when nobody is listening on the socket (service not running).
    public var isNotRunning: Bool {
        if case let .system(call, code) = self, call == "connect" {
            return code == ENOENT || code == ECONNREFUSED
        }
        return false
    }

    public var description: String {
        switch self {
        case let .pathTooLong(path): return "Socket path is too long: \(path)"
        case let .system(call, code): return "\(call) failed: \(String(cString: strerror(code)))"
        case .emptyResponse: return "Empty response"
        }
    }
}

/// One request per connection, newline-delimited JSON. Small and dependency-free on purpose.
enum SocketIO {
    static let maxMessageSize = 64 * 1024

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        return try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, length) }
        }
    }

    static func configure(_ fd: Int32, timeout: TimeInterval) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads up to the first newline (or EOF). `deadline` limits the whole message: the socket's own
    /// timeout restarts with every read, so a client trickling bytes would never hit it.
    static func readMessage(_ fd: Int32, deadline: DispatchTime? = nil) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < maxMessageSize {
            if let deadline { try waitForData(fd, until: deadline) }
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw SocketError.system(call: "read", errno: errno)
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if let newline = data.firstIndex(of: 0x0A) {
                return Data(data[data.startIndex..<newline])
            }
        }
        return data
    }

    private static func waitForData(_ fd: Int32, until deadline: DispatchTime) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline.uptimeNanoseconds > now else { break }
            var events = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&events, 1, Int32((deadline.uptimeNanoseconds - now) / 1_000_000) + 1)
            if ready > 0 { return }
            if ready == 0 { break }
            if errno != EINTR { throw SocketError.system(call: "poll", errno: errno) }
        }
        throw SocketError.system(call: "read", errno: ETIMEDOUT)
    }

    static func writeMessage(_ fd: Int32, _ message: Data) throws {
        var payload = message
        payload.append(0x0A)
        try payload.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system(call: "write", errno: errno)
                }
                offset += written
            }
        }
    }
}

/// The client of one server connection, open until it gets its reply.
public final class UnixPeer {
    public let uid: uid_t
    /// The connecting process (for SSH-forwarded requests, the local `ssh` client).
    public let pid: Int32?
    /// Identifies that process for code-signature checks; unlike a PID it is never reused.
    public let auditToken: Data?

    private let fd: Int32
    private let queue: DispatchQueue
    // Everything below is only touched on `queue`.
    private var isOpen = true
    private var hungUp = false
    private var watcher: DispatchSourceRead?
    private var disconnectHandler: (() -> Void)?

    fileprivate init(fd: Int32, uid: uid_t, queue: DispatchQueue) {
        self.fd = fd
        self.uid = uid
        self.queue = queue
        pid = ProcessTree.peerPID(of: fd)
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        auditToken = getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0
            ? withUnsafeBytes(of: &token) { Data($0) }
            : nil
    }

    /// Calls `handler` on the server's queue if the client goes away before it got its reply.
    public func onDisconnect(_ handler: @escaping () -> Void) {
        queue.async {
            if self.hungUp { return handler() }
            guard self.isOpen else { return }
            self.disconnectHandler = handler
            self.watch()
        }
    }

    fileprivate func reply(_ response: Data) {
        queue.async {
            guard self.isOpen else { return }
            try? SocketIO.writeMessage(self.fd, response)
            self.close()
        }
    }

    private func watch() {
        guard watcher == nil else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.isOpen else { return }
            var buffer = [UInt8](repeating: 0, count: 512)
            let count = recv(self.fd, &buffer, buffer.count, MSG_DONTWAIT)
            // Anything sent after the request is ignored; end of file or an error means it left.
            if count > 0 || (count < 0 && (errno == EAGAIN || errno == EINTR)) { return }
            self.hungUp = true
            let handler = self.disconnectHandler
            self.close()
            handler?()
        }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        watcher = source
        source.resume()
    }

    /// Closes the connection exactly once (a watched descriptor closes when its source is cancelled).
    private func close() {
        guard isOpen else { return }
        isOpen = false
        disconnectHandler = nil
        if let watcher {
            watcher.cancel()
            self.watcher = nil
        } else {
            Darwin.close(fd)
        }
    }
}

public final class UnixSocketServer {
    public typealias Authorizer = (_ peerUID: uid_t) -> Bool
    public typealias Handler = (_ request: Data) -> Data
    /// Answers whenever it is ready by calling `reply` once (e.g. after the user decides).
    public typealias AsyncHandler = (_ request: Data, _ peer: UnixPeer, _ reply: @escaping (Data) -> Void) -> Void

    private let path: String
    private let source: DispatchSourceRead

    /// Starts listening immediately. Requests are handled serially on `queue`.
    public convenience init(
        path: String,
        permissions: mode_t,
        queue: DispatchQueue,
        authorize: @escaping Authorizer,
        handler: @escaping Handler
    ) throws {
        try self.init(path: path, permissions: permissions, queue: queue, authorize: authorize) { request, _, reply in
            reply(handler(request))
        }
    }

    /// Starts listening immediately. Each connection stays open until its reply is sent,
    /// so a slow answer doesn't block other clients.
    public init(
        path: String,
        permissions: mode_t,
        queue: DispatchQueue,
        authorize: @escaping Authorizer,
        asyncHandler: @escaping AsyncHandler
    ) throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system(call: "socket", errno: errno) }
        do {
            try SocketIO.withAddress(path) { address, length in
                guard bind(fd, address, length) == 0 else { throw SocketError.system(call: "bind", errno: errno) }
            }
            guard chmod(path, permissions) == 0 else { throw SocketError.system(call: "chmod", errno: errno) }
            guard listen(fd, 16) == 0 else { throw SocketError.system(call: "listen", errno: errno) }
        } catch {
            close(fd)
            throw error
        }

        self.path = path
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            Self.serve(client, queue: queue, authorize: authorize, handler: asyncHandler)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit {
        source.cancel()
        unlink(path)
    }

    private static func serve(_ client: Int32, queue: DispatchQueue, authorize: Authorizer, handler: AsyncHandler) {
        let deadline = DispatchTime.now() + 3
        SocketIO.configure(client, timeout: 2)

        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(client, &uid, &gid) == 0, authorize(uid) else {
            close(client)
            return
        }
        // Looked up before reading: a client that has already left can't be identified.
        let peer = UnixPeer(fd: client, uid: uid, queue: queue)
        guard let request = try? SocketIO.readMessage(client, deadline: deadline), !request.isEmpty else {
            close(client)
            return
        }
        handler(request, peer) { peer.reply($0) }
    }
}

public enum UnixSocketClient {
    public static func roundTrip(path: String, request: Data, timeout: TimeInterval = 3) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system(call: "socket", errno: errno) }
        defer { close(fd) }
        SocketIO.configure(fd, timeout: timeout)

        try SocketIO.withAddress(path) { address, length in
            guard connect(fd, address, length) == 0 else { throw SocketError.system(call: "connect", errno: errno) }
        }
        try SocketIO.writeMessage(fd, request)
        let response = try SocketIO.readMessage(fd)
        guard !response.isEmpty else { throw SocketError.emptyResponse }
        return response
    }
}
