import CWayland
import Glibc
import SwiftWaylandCommon
import Synchronization

public enum WaylandConnectionError: Error, Sendable, CustomStringConvertible {
    case disconnected(errno: Int32)
    case protocolError(interface: String, objectId: UInt32, code: UInt32)
    case readFailed(errno: Int32)
    case flushFailed(errno: Int32)
    case dispatchFailed(errno: Int32)

    public var description: String {
        switch self {
        case .disconnected(let code):
            return "Wayland connection disconnected: \(String(cString: strerror(code)))"
        case .protocolError(let interface, let objectId, let code):
            return "Wayland protocol error \(code) on \(interface)@\(objectId)"
        case .readFailed(let code):
            return "Wayland read failed: \(String(cString: strerror(code)))"
        case .flushFailed(let code):
            return "Wayland flush failed: \(String(cString: strerror(code)))"
        case .dispatchFailed(let code):
            return "Wayland dispatch failed: \(String(cString: strerror(code)))"
        }
    }

    static func fromDisplay(
        _ display: OpaquePointer,
        fallbackErrno: Int32
    ) -> WaylandConnectionError {
        let code = wl_display_get_error(display)
        if code == EPROTO {
            var interface: UnsafePointer<wl_interface>?
            var id: UInt32 = 0
            let protocolCode = wl_display_get_protocol_error(display, &interface, &id)
            let name = interface.map { String(cString: $0.pointee.name) } ?? "unknown"
            return .protocolError(interface: name, objectId: id, code: protocolCode)
        }
        return .disconnected(errno: code != 0 ? code : fallbackErrno)
    }
}

public final class Connection: Sendable {
    nonisolated(unsafe) let rawDisplay: OpaquePointer

    // for `wl_display_dispatch_pending`
    // libwayland-client dont expect people to share 1 queue across multiple thread
    private let dispatchLock = Mutex(())

    public init(rawDisplay: OpaquePointer) {
        self.rawDisplay = rawDisplay
    }

    public convenience init() {
        self.init(rawDisplay: wl_display_connect(nil))
    }

    public var display: WlDisplay {
        WlDisplay(
            from: ProxyInner(id: 1, version: 1, raw: rawDisplay, queue: nil, connection: self),
            listener: nil
        )
    }

    deinit {
        disconnect()
    }
}

// MARK: Message

extension Connection {
    // have queue -> may have listener
    // the queue is not Sendable so listener will be in the same isolation domain
    public func sendConstructor<Output: Proxy>(
        _ proxy: any Proxy,
        _ opcode: UInt32,
        _ interface: Output.Type,
        _ version: UInt32,
        _ queue: EventQueue,
        _ listener: Output.Listener?,
        destructor: Bool = false,
        _ args: borrowing [Arg]
    ) -> Output {
        let rawProxy = send(
            proxy, opcode,
            returning: interface,
            version: version,
            destructor: destructor,
            args: args
        )!
        return createSwiftObject(
            from: rawProxy, queue: queue.channel, listener: listener, type: interface)
    }

    // no queue -> no listener, inherit parent. wont matter
    public func sendConstructor<Output: Proxy>(
        _ proxy: any Proxy,
        _ opcode: UInt32,
        _ interface: Output.Type,
        _ version: UInt32,
        destructor: Bool = false,
        _ args: borrowing [Arg]
    ) -> Output {
        let rawProxy = send(
            proxy, opcode,
            returning: interface,
            version: version,
            destructor: destructor,
            args: args
        )!
        return createSwiftObject(
            from: rawProxy, queue: proxy.queueChannel, listener: nil, type: interface)
    }

    public func send(
        _ proxy: any Proxy,
        _ opcode: UInt32,
        _ args: borrowing [Arg],
        destructor: Bool = false,
    ) {
        _ = send(proxy, opcode, destructor: destructor, args: args)
    }

    private func send(
        _ proxy: any Proxy,
        _ opcode: UInt32,
        returning interface: (any Proxy.Type)? = nil,
        version: UInt32 = 0,
        destructor: Bool = false,
        args: [Arg],
    ) -> OpaquePointer? {
        var deferred: [() -> Void] = []
        defer {
            for fn in deferred { fn() }
        }

        var arguments: [wl_argument] = []
        arguments.reserveCapacity(args.count)
        for arg in args {
            switch arg {
            case .int(let i):
                arguments.append(wl_argument(i: i))
            case .enum(let u):
                arguments.append(wl_argument(u: u))
            case .array(let buffer):
                let arr = UnsafeMutablePointer<wl_array>.allocate(capacity: 1)
                arr.initialize(
                    to: wl_array(
                        size: buffer.count,
                        alloc: buffer.count,
                        data: UnsafeMutableRawPointer(mutating: buffer.baseAddress)
                    ))
                deferred.append { arr.deallocate() }
                arguments.append(wl_argument(a: arr))
            case .fd(let fd):
                arguments.append(wl_argument(h: fd))
            case .fixed(let d):
                arguments.append(wl_argument(f: Int32(d * 256)))
            case .uint(let u):
                arguments.append(wl_argument(u: u))
            case .string(let s):
                let buffer = s.map { Array($0.utf8CString).toBuffer() }
                deferred.append { buffer?.deallocate() }
                arguments.append(wl_argument(s: buffer?.baseAddress))
            case .object(let proxy):
                arguments.append(wl_argument(o: proxy?.raw))
            case .newId:
                // ignored by libwayland-client
                arguments.append(wl_argument())
            }
        }

        let interfacePtr = interface?.ensureLoaded()
        if let interface, interfacePtr == nil {
            fatalError("Failed to load wl_interface for \(interface.interface.name)")
        }

        let flags: UInt32 = destructor ? UInt32(WL_MARSHAL_FLAG_DESTROY) : 0
        return wl_proxy_marshal_array_flags(
            proxy.raw, opcode, interfacePtr, version, flags, &arguments)
    }

    func createSwiftObject<T: Proxy>(
        from raw: OpaquePointer,
        queue: FifoQueue<QueuedEvent>?,
        listener: T.Listener?,
        type: T.Type
    ) -> T {
        let inner = ProxyInner(
            id: wl_proxy_get_id(raw),
            version: wl_proxy_get_version(raw),
            raw: raw,
            queue: queue,
            connection: self
        )

        let instance = T(from: inner, listener: listener)
        wl_proxy_add_dispatcher(
            raw, dispatcherFunction, Unmanaged.passUnretained(instance).toOpaque(), nil)
        return instance
    }
}

// MARK: Event Queue

extension Connection {
    public func createEventQueue(name: String? = nil) -> sending EventQueue {
        EventQueue(connection: self, name: name)
    }

    @discardableResult
    func pumpPending() -> Int32 {
        dispatchLock.withLock { _ in
            wl_display_dispatch_pending(rawDisplay)
        }
    }

    enum ReadResult {
        case read
        case timedOut
    }

    /// Blocks in `poll` until the socket is readable (or `timeout` elapses), reads
    /// incoming events from the socket, and routes them into their target `FifoQueue`s.
    @discardableResult
    func readEventsBlocking(timeout: Duration? = nil) throws(WaylandConnectionError) -> ReadResult {
        let readGuard = try acquireReadGuard()

        var events = Int16(POLLIN)
        if flush() < 0 {
            let err = errno
            guard err == EAGAIN else {
                throw .fromDisplay(rawDisplay, fallbackErrno: err)
            }
            events |= Int16(POLLOUT)
        }

        let pollTimeout: Int32 =
            timeout.map {
                let (seconds, attoseconds) = $0.components
                let ms = seconds * 1000 + attoseconds / 1_000_000_000_000_000
                return Int32(clamping: max(0, ms))
            } ?? -1

        var pfd = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let pollResult = poll(&pfd, 1, pollTimeout)
            if pollResult < 0 {
                let err = errno
                if err == EINTR && timeout == nil { continue }
                throw .readFailed(errno: err)
            }
            if pollResult == 0 { return .timedOut }
            break
        }

        if (pfd.revents & Int16(POLLOUT)) != 0 {
            _ = flush()
        }

        if readGuard.read() < 0 {
            throw .fromDisplay(rawDisplay, fallbackErrno: errno)
        }
        if pumpPending() < 0 {
            throw .fromDisplay(rawDisplay, fallbackErrno: errno)
        }
        return .read
    }

    private func acquireReadGuard() throws(WaylandConnectionError) -> ReadGuard {
        while true {
            if let readGuard = prepareRead() {
                return readGuard
            }
            if pumpPending() < 0 {
                throw .fromDisplay(rawDisplay, fallbackErrno: errno)
            }
        }
    }
}

// MARK: Raw ops

extension Connection {
    public var fd: Int32 {
        wl_display_get_fd(rawDisplay)
    }

    @discardableResult
    public func flush() -> Int32 {
        wl_display_flush(rawDisplay)
    }

    /// Announces an intention to read from the socket.
    /// Returns `nil` if libwayland's buffer still has pending events to route.
    public func prepareRead() -> ReadGuard? {
        guard wl_display_prepare_read(rawDisplay) == 0 else { return nil }
        return ReadGuard(display: rawDisplay)
    }

    public func disconnect() {
        wl_display_disconnect(self.rawDisplay)
    }
}

// stolen from wayland-rs
/// after prepared, either cancel or read from socket (into libwayland buffer)
public struct ReadGuard: ~Copyable {
    private let display: OpaquePointer

    init(display: OpaquePointer) {
        self.display = display
    }

    /// Blocks while other threads still hold a prepared read.
    @discardableResult
    public consuming func read() -> Int32 {
        let result = wl_display_read_events(display)
        discard self
        return result
    }

    deinit {
        wl_display_cancel_read(display)
    }
}

// MARK: Dispatch

public let dispatcherFunction: wl_dispatcher_func_t = { userData, target, opcode, _, args in
    guard
        target != nil,
        let userData,
        let proxy =
            Unmanaged<AnyObject>.fromOpaque(userData).takeUnretainedValue()
            as? (any Proxy)
    else {
        return -1
    }

    return proxy.enqueue(opcode: opcode, args: args!) ? 0 : -1
}

extension Proxy {
    fileprivate func enqueue(opcode: UInt32, args: UnsafePointer<wl_argument>) -> Bool {
        do {
            var reader = ArgumentReader(args, parent: self)
            let event = try Self.Event(from: &reader, opcode: opcode)
            let isDestructor = event.isDestructor

            if let channel = self.queueChannel, self.listener != nil {
                channel.push(
                    QueuedEvent {
                        self.listener?(event)
                        if isDestructor { self.inner.destroy() }
                    }
                )
            } else if isDestructor {
                // synchronouse destroy for those without queue
                self.inner.destroy()
            }
            return true
        } catch {
            print(error)
            return false
        }
    }
}

extension Array {
    fileprivate consuming func toBuffer() -> UnsafeBufferPointer<Element> {
        let buffer = UnsafeMutableBufferPointer<Element>.allocate(capacity: self.count)
        _ = buffer.initialize(from: self)
        return UnsafeBufferPointer(buffer)
    }
}
