import CWayland

public struct ArgumentReader {
    var current: UnsafePointer<wl_argument>
    let parent: any Proxy

    // TODO: accept just a connection
    init(_ args: UnsafePointer<wl_argument>, parent: any Proxy) {
        self.current = args
        self.parent = parent
    }

    private mutating func consume() -> wl_argument {
        defer { self.current += 1 }  // 1 stride
        return self.current.pointee
    }

    public mutating func int() -> Int32 {
        consume().i
    }

    public mutating func uint() -> UInt32 {
        consume().u
    }

    public mutating func fd() -> Int32 {
        consume().h
    }

    public mutating func array() -> [UInt8] {
        let array = consume().a!
        let size = array.pointee.size
        guard size > 0, let data = array.pointee.data else {
            return []
        }
        return Array(UnsafeRawBufferPointer(start: data, count: size))
    }

    public mutating func string() -> String {
        String(cString: consume().s)
    }

    public mutating func nullableString() -> String? {
        let arg = consume()
        if arg.s == nil {
            return nil
        }
        return String(cString: arg.s)
    }

    public mutating func object() -> (any Proxy)? {
        let arg = consume()
        if arg.o == nil {
            return nil
        }

        return
            (Unmanaged<AnyObject>
            .fromOpaque(wl_proxy_get_user_data(arg.o!))
            .takeUnretainedValue()
            as? (any Proxy))
    }

    public mutating func object<P>(type: P.Type) -> P? where P: Proxy {
        object() as? P
    }

    public mutating func newId<P>(type: P.Type) -> P where P: Proxy {
        parent.connection.createSwiftObject(
            from: consume().o, queue: parent.queueChannel, listener: nil, type: P.self)
    }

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
