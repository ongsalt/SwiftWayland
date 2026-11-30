// This file is ported version of https://github.com/Smithay/wayland-rs/blob/master/wayland-client/src/globals.rs
import Glibc
@_exported import SwiftWaylandCommon

public struct Global: Sendable {
    public let name: UInt32
    public let interfaceName: String
    public let version: UInt32
}

public enum BindError: Error, Sendable {
    case unsupportedVersion(requested: ClosedRange<UInt32>, presented: UInt32)
    case notPresent(requestedProtocol: String)
}

public enum GlobalsError: Error, Sendable {
    case roundtripFailed(errno: Int32)
}

public final class Globals {
    public var registry: WlRegistry!
    public let queue: EventQueue
    private var connection: Connection {
        registry.inner.connection
    }
    public private(set) var globals: [Global] = []

    public init(connection: Connection, on queue: EventQueue? = nil, roundtrip: Bool = true) throws
    {
        let queue = queue ?? connection.createEventQueue(name: "globals")
        self.queue = queue
        self.registry = try connection.display.getRegistry(on: queue) { [weak self] event in
            guard let self else { return }
            switch event {
            case .global(let name, let interfaceName, let version):
                self.globals.append(
                    Global(
                        name: name, interfaceName: interfaceName, version: version))
            case .globalRemove(let name):
                // how do we handle this tho, destroy every object???
                self.globals.removeAll(where: { $0.name == name })
            }
        }

        if roundtrip && queue.roundtrip() < 0 {
            throw GlobalsError.roundtripFailed(errno: errno)
        }
    }

    private func resolveGlobal<T: Proxy>(
        to type: T.Type,
        version: ClosedRange<UInt32>
    ) throws(BindError) -> (name: UInt32, version: UInt32) {
        if version.upperBound > type.interface.version {
            // This is a fatalError because it's a compile-time programmer error, not a runtime error.
            fatalError(
                "Maximum version (\(version.upperBound)) of \(type.interface.name) was higher than the proxy's maximum version (\(type.interface.version)); outdated wayland XML files"
            )
        }

        guard let global = self.globals.first(where: { type.interface.name == $0.interfaceName })
        else {
            if globals.count == 0 {
                print(
                    "Please call queue.roundtrip() at least once after initializing a Globals")
            }
            throw .notPresent(requestedProtocol: type.interface.name)
        }

        if global.version < version.lowerBound {
            throw .unsupportedVersion(requested: version, presented: global.version)
        }

        let negotiatedVersion = min(version.upperBound, UInt32(global.version))
        return (global.name, negotiatedVersion)
    }

    public func bind<T: Proxy>(
        to type: T.Type,
        version: ClosedRange<UInt32>
    ) throws(BindError) -> T {
        let (name, negotiatedVersion) = try resolveGlobal(to: type, version: version)
        return registry.bind(name: name, version: negotiatedVersion, interface: T.self)
    }

    public func bind<T: Proxy>(
        to type: T.Type,
        version: ClosedRange<UInt32>,
        on queue: EventQueue,
        listener: T.Listener? = nil
    ) throws(BindError) -> T {
        let (name, negotiatedVersion) = try resolveGlobal(to: type, version: version)
        return registry.bind(
            name: name, version: negotiatedVersion, interface: T.self, on: queue, listener: listener
        )
    }
}

extension WlRegistry {
    public func bind<T: Proxy>(
        name: UInt32,
        version: UInt32,
        interface: T.Type
    ) -> T {
        inner.connection.sendConstructor(
            self, 0,
            interface,
            version,
            [
                .uint(name),
                .string(interface.interface.name),
                .uint(version),
                .newId,
            ]
        )
    }

    public func bind<T: Proxy>(
        name: UInt32,
        version: UInt32,
        interface: T.Type,
        on queue: EventQueue,
        listener: T.Listener? = nil
    ) -> T {
        inner.connection.sendConstructor(
            self, 0,
            interface,
            version,
            queue,
            listener,
            [
                .uint(name),
                .string(interface.interface.name),
                .uint(version),
                .newId,
            ]
        )
    }
}
