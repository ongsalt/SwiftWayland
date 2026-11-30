import CWayland
import Synchronization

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
    public var id: UInt32
    public var version: UInt32
    public var raw: OpaquePointer
    public var queue: EventQueue
    public var connection: Connection
    private let _isAlive = Atomic<Bool>(true)
}

extension Proxy {
    var raw: OpaquePointer { inner.raw }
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

public enum DecodingError: Error {
    case unknownEnumCase(case: UInt32, enumName: String)
    case badMessage(opcode: UInt32)
}

public protocol MessageProtocol {
    var isDestructor: Bool { get }
    init(from reader: inout some ArgumentReader, opcode: UInt32) throws(DecodingError)
}

extension MessageProtocol {
    public var isDestructor: Bool { false }
}

public struct NoEvent: MessageProtocol {
    public init(from reader: inout some ArgumentReader, opcode: UInt32) throws(DecodingError) {}
}

// only wire type
public protocol ArgumentReader: ~Copyable, ~Escapable {
    mutating func int() -> Int32
    mutating func uint() -> UInt32
    mutating func fd() -> Int32
    // NON OWNING, do not free this
    mutating func array() -> UnsafeRawBufferPointer

    mutating func string() -> String
    mutating func nullableString() -> String?

    mutating func object() -> (any Proxy)?
    mutating func object<P>(type: P.Type) -> P? where P: Proxy

    // it now can be null when either object is actually nullable OR its dead
    // mutating func nullableObject() -> (any Proxy)?

    mutating func newId<P: Proxy>(type: P.Type) -> P
}

extension ArgumentReader {
    public mutating func fixed() -> Double {
        Double(self.int()) / 256
    }

    public mutating func `enum`<T>(_ type: T.Type) throws(DecodingError) -> T
    where T: RawRepresentable, T.RawValue == UInt32 {
        let rawValue = self.uint()
        guard let instance = T(rawValue: rawValue) else {
            throw .unknownEnumCase(case: rawValue, enumName: String(describing: T.self))
        }
        return instance
    }

}

public enum WaylandProxyError: Error {
    case destroyed
    case unsupportedVersion(current: UInt32, required: UInt32)
}

// final class Parent: Sendable {
//     // var count = 1
//     func makeA() -> A { A() }
// }

// class A {}
// actor Act {
//     func shit(a: A) {

//     }
// }

// @dynamicMemberLookup
// struct Wrapper<T: AnyObject> {
//     let instance: T
//     subscript<S>(dynamicMember key: KeyPath<T, S>) -> String {
//         let k = instance[keyPath: key]
//         return "key"
//     }
// }

// func tayfdty(_ p: Parent) async {
//     let a = p.makeA()

//     let act = Act()
//     await act.shit(a: a)
// }
