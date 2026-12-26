import Foundation

/// A made-up camera that answers like a real one. Used by the tests and by the app's `-demo` mode.
public actor SimulatedCamera: PTPTransport {
    public typealias Handler = @Sendable (PTPCommand) throws -> PTPReply
    public nonisolated let usbVendor: Int
    public nonisolated let title: String
    var handlers: [UInt16: Handler]
    var events: [Data]
    private(set) var received: [PTPCommand] = []

    init(title: String, usbVendor: Int, events: [Data] = [], handlers: [UInt16: Handler]) {
        self.title = title
        self.usbVendor = usbVendor
        self.events = events
        self.handlers = handlers
    }

    public func transact(_ c: PTPCommand) async throws -> PTPReply {
        received.append(c)
        if c.operation == 0x9116 { return PTPReply(data: events.isEmpty ? Data(count: 8) : events.removeFirst()) }
        return try handlers[c.operation]?(c) ?? PTPReply(code: 0x2005)
    }
}

/// Writes camera datasets, the reverse of the parsers.
enum Build {
    static func string(_ s: String) -> Data {
        guard !s.isEmpty else { return Data([0]) }
        var d = Data([UInt8(s.utf16.count + 1)])
        s.utf16.forEach { d.append(le: $0) }
        d.append(le: UInt16(0))
        return d
    }

    static func array<T: FixedWidthInteger>(_ a: [T]) -> Data {
        var d = Data()
        d.append(le: UInt32(a.count))
        a.forEach { d.append(le: $0) }
        return d
    }

    static func deviceInfo(_ maker: String, _ model: String, _ version: String, _ serial: String,
                           operations: [UInt16], properties: [UInt16] = []) -> Data {
        var d = Data()
        d.append(le: UInt16(100)); d.append(le: UInt32(6)); d.append(le: UInt16(100))
        d += string("microsoft.com: 1.0;")
        d.append(le: UInt16(0))
        d += array(operations) + array([UInt16]()) + array(properties) + array([UInt16]()) + array([UInt16]())
        return d + string(maker) + string(model) + string(version) + string(serial)
    }

    static func property(_ code: UInt16, type: UInt16, writable: Bool = false, value: Data, form: Data = Data([0]),
                         sonyEnabled: UInt8? = nil) -> Data {
        var d = Data()
        d.append(le: code); d.append(le: type); d.append(writable ? 1 : 0)
        if let sonyEnabled { d.append(sonyEnabled) }
        return d + value + value + form
    }

    static func bytes<T: FixedWidthInteger>(_ v: T...) -> Data {
        var d = Data(); v.forEach { d.append(le: $0) }; return d
    }

    static func canonEvents(_ list: [(UInt32, Data)]) -> Data {
        var d = Data()
        for (code, body) in list {
            d.append(le: UInt32(12 + body.count)); d.append(le: UInt32(0xC189)); d.append(le: code); d += body
        }
        d.append(le: UInt32(8)); d.append(le: UInt32(0))
        return d
    }

    static func storage(_ label: String, capacity: UInt64, free: UInt64, images: UInt32) -> Data {
        var d = Data(count: 6)
        d.append(le: capacity); d.append(le: free); d.append(le: images)
        return d + string("") + string(label)
    }

    static func object(_ name: String, _ date: String) -> Data { Data(count: 52) + string(name) + string(date) + string("") }

    static func ascii(_ s: String) -> Data { Data(s.utf8) + Data([0]) }

    static func ptpTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.string(from: d)
    }
}

extension SimulatedCamera {
    static func respond(_ d: Data) -> Handler { { _ in PTPReply(data: d) } }
    static func card(_ label: String) -> [UInt16: Handler] {
        [0x1004: respond(Build.array([UInt32(0x0001_0001)])),
         0x1005: respond(Build.storage(label, capacity: 128_000_000_000, free: 81_500_000_000, images: 2412))]
    }
    static func described(_ table: [UInt16: Data]) -> Handler {
        { c in
            guard let d = table[UInt16(c.parameters[0])] else { return PTPReply(code: 0x200A) }
            return PTPReply(data: d)
        }
    }

    public static func canonR7() -> SimulatedCamera {
        let wall = UInt32(Date().timeIntervalSince1970) &+ UInt32(bitPattern: Int32(TimeZone.current.secondsFromGMT())) &- 95
        let first = Build.canonEvents([
            (0xD101, Build.bytes(UInt16(0x20))), (0xD102, Build.bytes(UInt16(0x88))), (0xD103, Build.bytes(UInt16(0x68))),
            (0xD111, Build.bytes(UInt16(4))), (0xD113, Build.bytes(wall)), (0xD11B, Build.bytes(UInt32(2412))),
            (0xD1D8, Build.ascii("RF100-500mm F4.5-7.1 L IS USM")), (0xD1AB, Build.bytes(UInt32(0))),
            (0xD21A, Build.bytes(UInt32(1))), (0xD21C, Build.bytes(UInt32(20), 1, 75, 3, 0)),
            (0xD19A, Build.bytes(UInt32(7))),
        ])
        let second = Build.canonEvents([
            (0xD167, Build.bytes(UInt32(16), 1, 42_000, 61_000)), (0xD1AF, Build.ascii("000000000000")),
            (0xD1D0, Build.ascii("Demo")),
        ])
        var h = card("SD1")
        h[0x1001] = respond(Build.deviceInfo("Canon Inc.", "Canon EOS R7", "3-1.8.0", "0000",
            operations: [0x1001, 0x1004, 0x1005, 0x1014, 0x9108, 0x9114, 0x9115, 0x9116, 0x9127]))
        for op: UInt16 in [0x9114, 0x9115, 0x9127] { h[op] = respond(Data()) }
        h[0x9108] = respond(Build.bytes(UInt32(0)) + Build.array([UInt32(0xC189)]) + Build.array([UInt32(0xD169), 0xD1AC]))
        return SimulatedCamera(title: "Canon EOS R7", usbVendor: 0x04A9, events: [first, Data(count: 8), Data(count: 8), second], handlers: h)
    }

    public static func fujiXT3() -> SimulatedCamera {
        var h = card("Slot 1")
        h[0x1001] = respond(Build.deviceInfo("FUJIFILM", "X-T3", "4.50", "0000",
            operations: [0x1001, 0x1004, 0x1005, 0x1014], properties: [0x5001, 0x5007, 0x5011]))
        h[0x1014] = described([
            0x5001: Build.property(0x5001, type: 2, value: Data([88]), form: Data([1, 0, 100, 1])),
            0x5007: Build.property(0x5007, type: 4, writable: true, value: Build.bytes(UInt16(280)),
                                   form: Data([2]) + Build.bytes(UInt16(3), 280, 400, 560)),
            0x5011: Build.property(0x5011, type: 0xFFFF, writable: true, value: Build.string(Build.ptpTime(Date()))),
            0xD310: Build.property(0xD310, type: 6, value: Build.bytes(UInt32(18_342 << 16))),
            0xD36D: Build.property(0xD36D, type: 0xFFFF, value: Build.string("XF16-55mmF2.8 R LM WR")),
        ])
        return SimulatedCamera(title: "FUJIFILM X-T3", usbVendor: 0x04CB, handlers: h)
    }

    public static func nikonZ6() -> SimulatedCamera {
        var h = card("Slot 1")
        h[0x1001] = respond(Build.deviceInfo("Nikon Corporation", "Z 6", "V1.40", "0000",
            operations: [0x1001, 0x1004, 0x1005, 0x1007, 0x1008, 0x1014, 0x101B, 0x90CA], properties: [0x5001]))
        h[0x90CA] = respond(Build.array([UInt16(0xD0E0)]))
        h[0x1014] = described([
            0x5001: Build.property(0x5001, type: 2, value: Data([61])),
            0xD0E0: Build.property(0xD0E0, type: 2, value: Data([12])),
        ])
        h[0x1007] = respond(Build.array([UInt32(1), 2, 3]))
        h[0x1008] = { c in
            let names = [UInt32(1): ("DSC_0001.NEF", "20261201T100000"), 2: ("DSC_0002.NEF", "20261220T100000"), 3: ("CLIP.MOV", "20261224T100000")]
            let o = names[c.parameters[0]]!
            return PTPReply(data: Build.object(o.0, o.1))
        }
        h[0x101B] = { c in PTPReply(data: Data("photo \(c.parameters[0])".utf8)) }
        return SimulatedCamera(title: "Nikon Z 6", usbVendor: 0x04B0, handlers: h)
    }

    public static func sonyA7() -> SimulatedCamera {
        var h = card("Slot 1")
        h[0x1001] = respond(Build.deviceInfo("Sony Corporation", "ILCE-7M4", "3.0", "0000",
            operations: [0x1001, 0x1004, 0x1005, 0x9201, 0x9202, 0x9209]))
        h[0x9201] = respond(Data(count: 8))
        h[0x9202] = respond(Build.bytes(UInt16(0x12C)) + Build.array([UInt16(0xD218)]))
        var all = Build.bytes(UInt32(2), 0)
        // The first property carries the extra list newer bodies append.
        all += Build.property(0x5007, type: 4, writable: true, value: Build.bytes(UInt16(400)),
                              form: Data([2]) + Build.bytes(UInt16(2), 400, 560) + Build.bytes(UInt16(3), 280, 400, 560), sonyEnabled: 1)
        all += Build.property(0xD218, type: 1, value: Data([73]), sonyEnabled: 2)
        h[0x9209] = respond(all)
        return SimulatedCamera(title: "Sony ILCE-7M4", usbVendor: 0x054C, handlers: h)
    }
}
