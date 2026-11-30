import CWayland
import Synchronization

// MARK: Proxy

public enum WaylandProxyError: Error {
    case destroyed
    case unsupportedVersion(current: UInt32, required: UInt32)
}

public protocol Proxy: AnyObject, Identifiable, Sendable {
    associatedtype Event: MessageProtocol = NoEvent
    typealias Listener = (Event) -> Void

    var inner: ProxyInner { get }
    // TODO: this should not be public
    var listener: Listener? { get }

    init(from: consuming ProxyInner, listener: Listener?)

    static var interface: Interface { get }
    static var `protocol`: Protocol { get }
}

extension Proxy {
    var raw: OpaquePointer { inner.raw }
    var queueChannel: FifoQueue<QueuedEvent>? { inner.queue }

    public var connection: Connection { inner.connection }
    public var isAlive: Bool { inner.isAlive }
    public var interface: Interface {
        _read { yield Self.interface }
    }

    // TODO: reduce lock traffic, may be put a flag in each Proxy static field
    static func ensureLoaded() -> UnsafePointer<wl_interface> {
        return CRuntimeInfo.shared.withLock {
            $0.addIfNotExists(protocol: self.protocol)
            return $0.interfaces[self.interface.name]!
        }
    }

    /// Destroy client side proxy
    public func destroyProxy() {
        inner.destroy()
    }
}

public struct ProxyInner: ~Copyable, @unchecked Sendable {
    public let id: UInt32
    public let version: UInt32
    public let raw: OpaquePointer
    let queue: FifoQueue<QueuedEvent>?
    public let connection: Connection
    private let _isAlive = Atomic<Bool>(true)
}

extension ProxyInner {
    public var isAlive: Bool {
        _isAlive.load(ordering: .relaxed)
    }

    @discardableResult
    func markDead() -> Bool {
        _isAlive.exchange(false, ordering: .relaxed)
    }

    public func destroy() {
        if isAlive {
            markDead()
            wl_proxy_set_user_data(raw, nil)
            wl_proxy_destroy(raw)
        }
    }
}

// MARK: Event

public enum DecodingError: Error {
    case unknownEnumCase(case: UInt32, enumName: String)
    case badMessage(opcode: UInt32)
}

public protocol MessageProtocol {
    var isDestructor: Bool { get }
    init(from reader: inout ArgumentReader, opcode: UInt32) throws(DecodingError)
}

extension MessageProtocol {
    public var isDestructor: Bool { false }
}

public struct NoEvent: MessageProtocol {
    public init(from reader: inout ArgumentReader, opcode: UInt32) throws(DecodingError) {}
}
