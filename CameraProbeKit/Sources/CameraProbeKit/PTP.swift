import Foundation

public enum PTPError: Error, LocalizedError, Equatable {
    case truncated
    case unsupportedType(UInt16)
    case blocked(String)
    case timeout(UInt16)
    case disconnected
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .truncated: "The camera sent less data than expected."
        case .unsupportedType(let t): "Unknown data type \(hex(t))."
        case .blocked(let why): "Blocked by the read-only check: \(why)"
        case .timeout(let op): "The camera stopped answering (command \(hex(op))). Turn it off and on, then try again."
        case .disconnected: "The camera was disconnected."
        case .transport(let message): message
        }
    }
}

public func hex<T: BinaryInteger>(_ value: T) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return "0x" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
}

/// Little-endian reader that throws, never traps, on short or malformed data.
struct ByteReader {
    let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) { bytes = [UInt8](data) }
    init(_ data: Data, at offset: Int) { bytes = [UInt8](data); self.offset = offset }

    var remaining: Int { max(0, bytes.count - offset) }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw PTPError.truncated }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }

    mutating func integer<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T {
        let raw = try take(T.bitWidth / 8)
        var value: UInt64 = 0
        for (i, b) in raw.enumerated() { value |= UInt64(b) << (8 * UInt64(i)) }
        return T(truncatingIfNeeded: value)
    }

    func peek<T: FixedWidthInteger>(_: T.Type = T.self) -> T? {
        var copy = self
        return try? copy.integer(T.self)
    }

    /// PTP string: a count of UTF-16 units including the terminator, then the units.
    mutating func string() throws -> String {
        let count = Int(try integer(UInt8.self))
        var units: [UInt16] = []
        for _ in 0..<count { units.append(try integer()) }
        if let end = units.firstIndex(of: 0) { units.removeSubrange(end...) }
        return String(decoding: units, as: UTF16.self)
    }

    mutating func array<T: FixedWidthInteger>(_: T.Type = T.self) throws -> [T] {
        let count = Int(try integer(UInt32.self))
        guard count <= remaining / (T.bitWidth / 8) else { throw PTPError.truncated }
        return try (0..<count).map { _ in try integer(T.self) }
    }
}

public enum PTPValue: Equatable, Sendable {
    case int(Int64)
    case uint(UInt64)
    case string(String)
    case list([PTPValue])
    case bytes([UInt8])

    public var number: Int64? {
        switch self {
        case .int(let v): v
        case .uint(let v): Int64(exactly: v)
        default: nil
        }
    }

    public var text: String {
        switch self {
        case .int(let v): String(v)
        case .uint(let v): String(v)
        case .string(let v): v
        case .list(let v): v.map(\.text).joined(separator: ", ")
        case .bytes(let v): v.hexText
        }
    }
}

extension Sequence where Element == UInt8 {
    public var hexText: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}

extension ByteReader {
    mutating func value(type: UInt16) throws -> PTPValue {
        if type == 0xFFFF { return .string(try string()) }
        if type & 0x4000 != 0 {
            let element = type & ~0x4000
            let count = Int(try integer(UInt32.self))
            guard count <= remaining else { throw PTPError.truncated }
            return .list(try (0..<count).map { _ in try value(type: element) })
        }
        switch type {
        case 1: return .int(Int64(try integer(Int8.self)))
        case 2: return .uint(UInt64(try integer(UInt8.self)))
        case 3: return .int(Int64(try integer(Int16.self)))
        case 4: return .uint(UInt64(try integer(UInt16.self)))
        case 5: return .int(Int64(try integer(Int32.self)))
        case 6: return .uint(UInt64(try integer(UInt32.self)))
        case 7: return .int(try integer(Int64.self))
        case 8: return .uint(try integer(UInt64.self))
        case 9, 10: return .bytes(try take(16))
        default: throw PTPError.unsupportedType(type)
        }
    }
}

public struct DeviceInfo: Sendable, Equatable {
    public var vendorExtension: UInt32 = 0
    public var vendorDescription = ""
    public var operations: [UInt16] = []
    public var events: [UInt16] = []
    public var properties: [UInt16] = []
    public var manufacturer = ""
    public var model = ""
    public var version = ""
    public var serial = ""

    init(_ data: Data) throws {
        var r = ByteReader(data)
        _ = try r.integer(UInt16.self)
        vendorExtension = try r.integer()
        _ = try r.integer(UInt16.self)
        vendorDescription = try r.string()
        _ = try r.integer(UInt16.self)
        operations = try r.array()
        events = try r.array()
        properties = try r.array()
        _ = try r.array(UInt16.self)
        _ = try r.array(UInt16.self)
        manufacturer = try r.string()
        // Some bodies cut the trailing strings short; keep whatever arrived.
        model = (try? r.string()) ?? ""
        version = (try? r.string()) ?? ""
        serial = (try? r.string()) ?? ""
    }
}

struct PropertyDescription: Equatable {
    var code: UInt16
    var type: UInt16
    var writable: Bool
    var current: PTPValue
    var allowed: [PTPValue] = []
    var range: (min: PTPValue, max: PTPValue, step: PTPValue)?

    static func == (a: Self, b: Self) -> Bool {
        a.code == b.code && a.type == b.type && a.writable == b.writable
            && a.current == b.current && a.allowed == b.allowed
    }

    init(_ data: Data) throws {
        var r = ByteReader(data)
        try self.init(&r, sony: false)
    }

    init(_ r: inout ByteReader, sony: Bool) throws {
        code = try r.integer()
        type = try r.integer()
        writable = try r.integer(UInt8.self) != 0
        if sony { _ = try r.integer(UInt8.self) }  // Sony adds an "enabled" byte.
        _ = try r.value(type: type)
        current = try r.value(type: type)
        guard r.remaining > 0 else { return }
        switch try r.integer(UInt8.self) {
        case 1:
            range = (try r.value(type: type), try r.value(type: type), try r.value(type: type))
        case 2:
            allowed = try Self.list(&r, type: type)
            // 2024+ Sony bodies append a second list; a real property code is never below 0x200.
            if sony, let next = r.peek(UInt16.self), next < 0x200 {
                allowed = try Self.list(&r, type: type)
            }
        default: break
        }
    }

    private static func list(_ r: inout ByteReader, type: UInt16) throws -> [PTPValue] {
        let count = try r.integer(UInt16.self)
        return try (0..<count).map { _ in try r.value(type: type) }
    }
}

public struct StorageRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    public var capacityBytes: UInt64
    public var freeBytes: UInt64
    public var freeImages: UInt32?

    init(id: UInt32, _ data: Data) throws {
        var r = ByteReader(data)
        self.id = id
        _ = try r.take(6)
        capacityBytes = try r.integer()
        freeBytes = try r.integer()
        let images = try r.integer(UInt32.self)
        freeImages = images == .max ? nil : images
        let description = (try? r.string()) ?? ""
        let label = (try? r.string()) ?? ""
        name = [label, description].first { !$0.isEmpty } ?? "Card \(id >> 16)"
    }
}

struct ObjectInfo {
    var filename: String
    var captureDate: String

    init(_ data: Data) throws {
        var r = ByteReader(data, at: 52)
        filename = try r.string()
        captureDate = (try? r.string()) ?? ""
    }
}
