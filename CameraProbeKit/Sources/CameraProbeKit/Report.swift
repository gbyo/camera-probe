import Foundation

public enum Brand: String, Codable, Sendable, CaseIterable {
    case canon, nikon, sony, fujifilm, olympus, panasonic, leica, pentax, sigma, other

    public var name: String {
        switch self {
        case .olympus: "OM System / Olympus"
        case .pentax: "Pentax / Ricoh"
        case .other: "Camera"
        default: rawValue.capitalized
        }
    }

    public init(usbVendor: Int, manufacturer: String) {
        let byVendor: [Int: Brand] = [
            0x04A9: .canon, 0x04B0: .nikon, 0x054C: .sony, 0x04CB: .fujifilm, 0x07B4: .olympus,
            0x33A2: .olympus, 0x04DA: .panasonic, 0x1A98: .leica, 0x0A17: .pentax, 0x25FB: .pentax,
            0x05CA: .pentax, 0x1003: .sigma,
        ]
        if let brand = byVendor[usbVendor] { self = brand; return }
        let m = manufacturer.lowercased()
        let byName: [(String, Brand)] = [
            ("canon", .canon), ("nikon", .nikon), ("sony", .sony), ("fuji", .fujifilm),
            ("olympus", .olympus), ("omsystem", .olympus), ("om digital", .olympus),
            ("panasonic", .panasonic), ("leica", .leica), ("pentax", .pentax), ("ricoh", .pentax),
            ("sigma", .sigma),
        ]
        self = byName.first { m.contains($0.0) }?.1 ?? .other
    }
}

public struct Counter: Codable, Sendable, Equatable, Identifiable {
    public enum Precision: Codable, Sendable, Equatable {
        case exact
        /// The camera rounds up: the true value is within `step` below the number shown.
        case roundedUp(step: Int)
    }
    public var id: String { label + source }
    public var label: String
    public var value: Int
    public var precision: Precision
    public var source: String

    public var valueText: String { (precision == .exact ? "" : "≤ ") + value.formatted() }
}

public struct ClockReading: Codable, Sendable, Equatable {
    public var cameraTime: String
    /// Camera minus this Mac. Positive means the camera is ahead.
    public var offsetSeconds: Int

    public var summary: String {
        let s = abs(offsetSeconds)
        if s < 3 { return "Matches this Mac" }
        let amount: String = switch s {
        case ..<120: "\(s) sec"
        case ..<7200: "\(s / 60) min"
        case ..<172_800: "\(s / 3600) hr \(s % 3600 / 60) min"
        default: "\(s / 86_400) days"
        }
        return amount + (offsetSeconds > 0 ? " ahead" : " behind")
    }
}

public struct PropertyRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32 { UInt32(code) }
    public var code: UInt16
    public var name: String
    public var group: String
    public var value: String
    public var rawHex: String?
    public var writable: Bool?
    public var allowed: String?
    public var codeText: String { hex(code) }
}

public struct PhotoDetail: Codable, Sendable, Equatable, Identifiable {
    public var id: String { tag }
    public var tag: String
    public var value: String
}

public struct CameraReport: Codable, Sendable, Equatable {
    public var date = Date()
    public var brand = Brand.other
    public var manufacturer = ""
    public var model = ""
    public var firmware = ""
    public var serial = ""
    public var lens: String?
    public var battery: String?
    public var clock: ClockReading?
    public var counters: [Counter] = []
    public var storage: [StorageRecord] = []
    public var properties: [PropertyRecord] = []
    public var photo: [PhotoDetail] = []
    public var notes: [String] = []
    public var operations: [String] = []
    public var log: [LogEntry] = []

    public init() {}

    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }
}

enum Naming {
    static func name(_ code: UInt16, brand: Brand) -> String? {
        let vendor: [UInt16: String] = switch brand {
        case .canon: PropertyNames.canon
        case .nikon: PropertyNames.nikon
        case .sony: PropertyNames.sony
        case .fujifilm: PropertyNames.fuji
        case .olympus: PropertyNames.olympus
        case .leica: PropertyNames.leica
        default: [:]
        }
        let raw = PropertyNames.standard[code] ?? vendor[code] ?? PropertyNames.mtp[code]
        guard let raw, !raw.hasPrefix("UnknownProp") else { return nil }
        return words(raw)
    }

    /// "ShutterReleaseCounter" -> "Shutter Release Counter"
    static func words(_ s: String) -> String {
        s.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
    }

    static func group(_ name: String?) -> String {
        guard let n = name?.lowercased() else { return "Unknown" }
        let rules: [(String, [String])] = [
            ("Battery", ["battery", "power off"]),
            ("Counters", ["counter", "shot count", "history", "exchange"]),
            ("Lens", ["lens", "focal", "zoom", "extender"]),
            ("Flash", ["flash", "strob"]),
            ("Focus", ["focus", "af ", " af", "autofocus", "peaking"]),
            ("Exposure", ["exposure", "shutter", "aperture", "iso", "f number", "metering", "bracket"]),
            ("Video", ["movie", "video", "mov ", "record", "sound", "wind"]),
            ("Custom functions", ["custom", "my menu"]),
            ("Colour and image", ["white", "color", "colour", "picture", "image", "compression", "noise", "tone", "hdr", "tune", "wb"]),
            ("Camera", ["time", "date", "serial", "owner", "artist", "copyright", "nickname", "model", "version", "firmware", "storage", "folder", "network", "gps", "temp"]),
        ]
        return rules.first { $0.1.contains { n.contains($0) } }?.0 ?? "Other"
    }
}
