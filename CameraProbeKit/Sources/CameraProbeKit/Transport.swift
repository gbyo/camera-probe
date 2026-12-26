import Foundation

public struct PTPCommand: Sendable, Equatable {
    public var operation: UInt16
    public var parameters: [UInt32]

    public init(_ operation: UInt16, _ parameters: UInt32...) {
        self.operation = operation
        self.parameters = parameters
    }

    /// The USB command container. The system fills in its own transaction number.
    public var container: Data {
        var d = Data()
        d.append(le: UInt32(12 + 4 * parameters.count))
        d.append(le: UInt16(1))
        d.append(le: operation)
        d.append(le: UInt32(0))
        parameters.forEach { d.append(le: $0) }
        return d
    }
}

public struct PTPReply: Sendable, Equatable {
    public static let ok: UInt16 = 0x2001
    public var code: UInt16
    public var data: Data
    public var isOK: Bool { code == Self.ok }

    public init(code: UInt16 = PTPReply.ok, data: Data = Data()) {
        self.code = code
        self.data = data
    }

    /// ImageCaptureCore hands back two buffers. The response is recognised by its header instead of
    /// by argument order, and a data header is removed if one is present.
    public init(buffers a: Data, _ b: Data, operation: UInt16) throws {
        func header(_ d: Data) -> (length: UInt32, type: UInt16, code: UInt16)? {
            var r = ByteReader(d)
            guard let l = try? r.integer(UInt32.self), let t = try? r.integer(UInt16.self),
                  let c = try? r.integer(UInt16.self) else { return nil }
            return (l, t, c)
        }
        func isResponse(_ d: Data) -> Bool {
            guard d.count >= 12, d.count <= 32, let h = header(d) else { return false }
            return h.type == 3 && Int(h.length) == d.count
        }
        let response: Data, payload: Data
        if isResponse(b) { (response, payload) = (b, a) }
        else if isResponse(a) { (response, payload) = (a, b) }
        else { throw PTPError.transport("The camera's answer to \(hex(operation)) could not be read.") }
        code = header(response)!.code
        if payload.count >= 12, let h = header(payload), h.type == 2, h.code == operation,
           Int(h.length) == payload.count {
            data = Data(payload.dropFirst(12))
        } else {
            data = payload
        }
    }
}

extension Data {
    mutating func append<T: FixedWidthInteger>(le value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

/// Sends one command and returns its answer. There is deliberately no way to send data to the camera.
public protocol PTPTransport: Sendable {
    func transact(_ command: PTPCommand) async throws -> PTPReply
}

public struct LogEntry: Codable, Sendable, Equatable {
    public var command: String
    public var parameters: [String]
    public var response: String
    public var bytes: Int
}

/// Every command passes through here. Anything not on the list never reaches the camera.
actor ReadOnlyGate {
    private let transport: any PTPTransport
    private(set) var log: [LogEntry] = []
    private(set) var isDead = false

    init(_ transport: any PTPTransport) { self.transport = transport }

    static let allowed: [UInt16: String] = [
        0x1001: "GetDeviceInfo", 0x1004: "GetStorageIDs", 0x1005: "GetStorageInfo",
        0x1007: "GetObjectHandles", 0x1008: "GetObjectInfo", 0x1014: "GetDevicePropDesc",
        0x101B: "GetPartialObject",
        0x9108: "Canon GetDeviceInfoEx", 0x9114: "Canon SetRemoteMode", 0x9115: "Canon SetEventMode",
        0x9116: "Canon GetEvent", 0x9127: "Canon RequestDevicePropValue",
        0x90CA: "Nikon GetVendorPropCodes",
        0x9201: "Sony SDIO_Connect", 0x9202: "Sony GetExtDeviceInfo", 0x9209: "Sony GetAllExtDevicePropInfo",
    ]

    /// Vendor codes overlap between brands, so each one is only allowed for its own brand.
    static func check(_ c: PTPCommand, brand: Brand) throws {
        guard let name = allowed[c.operation] else {
            throw PTPError.blocked("\(hex(c.operation)) is not a known read-only command")
        }
        let owner: Brand? = name.hasPrefix("Canon") ? .canon : name.hasPrefix("Nikon") ? .nikon
            : name.hasPrefix("Sony") ? .sony : nil
        if let owner, owner != brand {
            throw PTPError.blocked("\(name) was meant for a different brand")
        }
        switch c.operation {
        case 0x9114, 0x9115:
            // Session-only modes: 1 while reading, 0 to put the camera back.
            guard c.parameters == [0] || c.parameters == [1] else {
                throw PTPError.blocked("\(name) with unexpected values")
            }
        case 0x9127 where c.parameters.first == 0xD1AC:
            // Asking for the old exact counter hangs newer bodies until they are power-cycled.
            throw PTPError.blocked("asking for 0xD1AC can freeze newer Canon cameras")
        default: break
        }
    }

    func send(_ command: PTPCommand, brand: Brand) async throws -> PTPReply {
        try Self.check(command, brand: brand)
        // After a timeout, more commands could make a stuck camera worse.
        if isDead { throw PTPError.timeout(command.operation) }
        func record(_ response: String, _ bytes: Int) {
            log.append(LogEntry(command: Self.allowed[command.operation]!, parameters: command.parameters.map { hex($0) },
                                response: response, bytes: bytes))
        }
        do {
            let reply = try await transport.transact(command)
            record(reply.isOK ? "OK" : hex(reply.code), reply.data.count)
            return reply
        } catch {
            record(error.localizedDescription, 0)
            switch error as? PTPError {
            case .timeout, .disconnected: isDead = true
            default: break
            }
            throw error
        }
    }
}
