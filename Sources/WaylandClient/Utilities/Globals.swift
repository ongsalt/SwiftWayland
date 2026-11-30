// This file is ported version of https://github.com/Smithay/wayland-rs/blob/master/wayland-client/src/globals.rs
import Glibc
@_exported import SwiftWaylandCommon

public struct Global {
    let name: UInt32
    let interfaceName: String
    let version: UInt32
}

public enum BindError: Error {
    case unsupportedVersion(requested: ClosedRange<UInt32>, presented: UInt32)
    case notPresent(requestedProtocol: String)
}

public enum GlobalsError: Error {
    case roundtripFailed(errno: Int32)
}

public final class Globals {
    public var registry: WlRegistry!
    private var connection: Connection {
        registry.inner.connection
    }
    public private(set) var globals: [Global] = []

    public init(connection: Connection, roundtrip: Bool = true) throws {
        self.registry = try connection.display.getRegistry { [weak self] event in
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

        if roundtrip && connection.roundtrip() < 0 {
            throw GlobalsError.roundtripFailed(errno: errno)
        }
    }

    public func bind<T>(to type: T.Type, version: ClosedRange<UInt32>, on queue: EventQueue? = nil)
        throws(BindError) -> T
    where T: Proxy {
        if version.upperBound > type.interface.version {
            // This is a fatalError because it's a compile-time programmer error, not a runtime error.
            fatalError(
                "Maximum version (\(version.upperBound)) of \(type.interface.name) was higher than the proxy's maximum version (\(type.interface.version)); outdated wayland XML files"
            )
        }

        // mutex???
        guard let global = self.globals.first(where: { type.interface.name == $0.interfaceName })
        else {
            if globals.count == 0 {
                print(
                    "Please call connection.roundtrip() at least once after initializing a Globals")
            }
            throw .notPresent(requestedProtocol: type.interface.name)
        }

        if global.version < version.lowerBound {
            throw .unsupportedVersion(requested: version, presented: global.version)
        }

        let version = min(version.upperBound, UInt32(global.version))

        return registry.bind(name: global.name, version: version, interface: T.self, queue: queue)
    }

}

extension WlRegistry {
    public func bind<T>(name: UInt32, version: UInt32, interface: T.Type, queue: EventQueue? = nil)
        -> T
    where T: Proxy {
        inner.connection.sendConstructor(
            self, 0,
            interface,
            version,
            queue,
            nil,
            [
                .uint(name),
                .string(interface.interface.name),
                .uint(version),
                .newId,
            ]
        )
    }
}
