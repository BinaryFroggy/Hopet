import Foundation
import Darwin

/// Unix Domain Socket server listening on ~/.hopet/run/hopetd.sock.
/// Implemented directly with the BSD socket API to avoid Network.framework compatibility issues with Unix paths.
///
/// Protocol: each client connection sends one length-prefixed JSON frame; the server may optionally write back one response frame (permission_ask uses this),
/// then closes the connection. For fire-and-forget events, the upper layer calls channel.reply(nil) to close.
///
/// On the synchronous request path (permission_ask), the upper layer holds the channel after receiving the frame while waiting for the user's decision. If the peer process
/// (hopet-emit) dies before the user answers (typically: the user denies in the cc terminal ⇒ cc kills emit),
/// the channel fires the callback registered via `onPeerDisconnect`, letting the upper layer clear the pending bubble from the UI
/// and avoid a dead bubble whose peer is already gone.
public final class SocketServer {
    public typealias FrameHandler = @Sendable (Data, ClientChannel) -> Void

    /// Bidirectional channel for a single connection. reply and onPeerDisconnect are mutually exclusive and fire once (first wins);
    /// either one closes the fd; call order doesn't matter.
    public final class ClientChannel: @unchecked Sendable {
        private let lock = NSLock()
        private let monitorQueue: DispatchQueue
        private var fd: Int32
        private var fired = false
        private var disconnectSource: DispatchSourceRead?
        private var disconnectHandler: (@Sendable () -> Void)?

        fileprivate init(fd: Int32, monitorQueue: DispatchQueue) {
            self.fd = fd
            self.monitorQueue = monitorQueue
        }

        /// Reply after the upper layer decides: non-nil data writes one response frame; nil means no reply, just close the connection.
        public func reply(_ data: Data?) {
            lock.lock()
            if fired { lock.unlock(); return }
            fired = true
            disconnectHandler = nil
            let source = disconnectSource
            disconnectSource = nil
            let localFd = fd
            fd = -1
            lock.unlock()

            source?.cancel()
            if let data {
                let resp = FrameCodec.encode(data)
                resp.withUnsafeBytes { raw in
                    var sent = 0
                    while sent < resp.count {
                        let r = write(localFd, raw.baseAddress!.advanced(by: sent), resp.count - sent)
                        if r <= 0 { break }
                        sent += r
                    }
                }
            }
            close(localFd)
        }

        /// Registers a cleanup callback for peer EOF/HUP and immediately starts a DispatchSource watching the fd.
        /// Important: the source must be attached synchronously here, not separately by the caller after onFrame -
        /// the upper layer's onFrame usually dispatches asynchronously to the main actor via `Task { @MainActor in ... }`,
        /// and an EOF arriving after the source resumes but before the handler is registered would be lost, leaving a dead bubble in the UI.
        /// Early-returns if reply has already fired; on the first call the source is created synchronously, and DispatchSource delivers
        /// any EOF that has already happened immediately on resume.
        public func onPeerDisconnect(_ handler: @escaping @Sendable () -> Void) {
            lock.lock()
            if fired { lock.unlock(); return }
            disconnectHandler = handler
            let needsSource = (disconnectSource == nil) && (fd >= 0)
            let localFd = fd
            var newSource: DispatchSourceRead? = nil
            if needsSource {
                newSource = DispatchSource.makeReadSource(fileDescriptor: localFd, queue: monitorQueue)
                disconnectSource = newSource
            }
            lock.unlock()

            guard let source = newSource else { return }
            source.setEventHandler { [weak self] in
                guard let self else { return }
                // Peek one byte to tell real data from EOF. In this protocol the client only waits for the response after sending its frame
                // and never writes again - so read > 0 is also abnormal, and treating it as EOF is equally safe.
                var byte: UInt8 = 0
                let n = read(localFd, &byte, 1)
                if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    self.fireDisconnect()
                }
            }
            source.resume()
        }

        private func fireDisconnect() {
            lock.lock()
            if fired { lock.unlock(); return }
            fired = true
            let handler = disconnectHandler
            disconnectHandler = nil
            let source = disconnectSource
            disconnectSource = nil
            let localFd = fd
            fd = -1
            lock.unlock()

            source?.cancel()
            if localFd >= 0 { close(localFd) }
            handler?()
        }
    }

    private let queue = DispatchQueue(label: "com.hopet.socket-server", qos: .userInitiated)
    private let acceptQueue = DispatchQueue(label: "com.hopet.socket-accept")
    private var listenFd: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let onFrame: FrameHandler

    public init(onFrame: @escaping FrameHandler) {
        self.onFrame = onFrame
    }

    public func start() throws {
        try HopetPaths.ensureDirectories()
        let socketURL = HopetPaths.socket
        let path = socketURL.path

        try? FileManager.default.removeItem(atPath: path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "Hopet.SocketServer", code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "socket() failed: \(String(cString: strerror(errno)))"])
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw NSError(domain: "Hopet.SocketServer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "socket path too long: \(path)"])
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: pathBytes.count + 1) { cptr in
                for (i, b) in pathBytes.enumerated() { cptr[i] = CChar(bitPattern: b) }
                cptr[pathBytes.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: "Hopet.SocketServer", code: Int(err),
                          userInfo: [NSLocalizedDescriptionKey: "bind() failed: \(String(cString: strerror(err)))"])
        }

        chmod(path, 0o600)

        guard listen(fd, 32) == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: "Hopet.SocketServer", code: Int(err),
                          userInfo: [NSLocalizedDescriptionKey: "listen() failed: \(String(cString: strerror(err)))"])
        }

        listenFd = fd
        startAcceptLoop()
        HopetLog.info("socket server listening at \(path)")
        HopetLog.trace("socket listening at \(path)")
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if listenFd >= 0 { close(listenFd); listenFd = -1 }
        try? FileManager.default.removeItem(at: HopetPaths.socket)
    }

    // MARK: -

    private func startAcceptLoop() {
        let fd = listenFd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            while true {
                var clientAddr = sockaddr()
                var len = socklen_t(MemoryLayout<sockaddr>.size)
                let client = accept(fd, &clientAddr, &len)
                if client < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    break
                }
                self.handle(client: client)
            }
        }
        source.resume()
        acceptSource = source
    }

    private func handle(client fd: Int32) {
        // Suppress SIGPIPE: after the peer hopet-emit is killed by its host (user denies in the cc terminal),
        // the socket enters close-wait; when the user later decides in the Hopet bubble and we reach write(fd, ...),
        // the kernel returns EPIPE and also sends SIGPIPE to the process. Hopet has no custom SIGPIPE handler, so the default
        // ⇒ kills the process outright. SO_NOSIGPIPE makes writes on this fd only return EPIPE, which the caller silently ignores.
        var noSigpipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE,
                       &noSigpipe, socklen_t(MemoryLayout<Int32>.size))

        let onFrame = self.onFrame
        queue.async {
            // Read the first complete frame.
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            var firstFrame: Data?
            while true {
                let n = chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                    read(fd, ptr.baseAddress, ptr.count)
                }
                if n <= 0 { break }
                buffer.append(chunk, count: n)
                let (frames, leftover) = FrameCodec.decode(buffer: buffer)
                buffer = leftover
                if let f = frames.first {
                    firstFrame = f
                    break
                }
            }

            guard let frame = firstFrame else {
                close(fd)
                return
            }

            let channel = ClientChannel(fd: fd, monitorQueue: self.queue)
            // No fallback timeout: the user may take a long time to decide in the bubble, and a local timeout would only make the buttons "fake-alive".
            // Abnormal exits are cleaned up by the source lazily attached when the upper layer registers onPeerDisconnect;
            // in the worst case the fd is reclaimed when the process exits.
            onFrame(frame, channel)
        }
    }
}
