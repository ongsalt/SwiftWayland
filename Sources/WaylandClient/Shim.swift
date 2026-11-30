@_exported import SwiftWaylandCommon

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
