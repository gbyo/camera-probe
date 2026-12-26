import Foundation

public protocol PhotoReader: Sendable {
    /// Returns the camera-related tags of a photo, or nil if they could not be read.
    func read(_ photoStart: Data) async -> [PhotoDetail]?
}

/// Reads camera tags with exiftool, entirely on this Mac. The photo is piped in, never saved.
public struct ExifTool: PhotoReader {
    let path: String

    public init?() {
        guard let p = ["/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        path = p
    }

    /// Only facts about the camera. No captions, names or locations.
    static let tags = [
        "Make", "Model", "SerialNumber", "InternalSerialNumber", "FirmwareVersion", "Software",
        "CanonFirmwareVersion", "ShutterCount", "ShutterCount2", "ShutterCount3", "MechanicalShutterCount",
        "ImageCount", "ImageCount2", "ImageCount3", "LensModel", "LensID", "LensSerialNumber",
        "CameraTemperature", "BatteryTemperature", "BatteryLevel", "ShutterMode", "DateTimeOriginal",
    ]

    public func read(_ photoStart: Data) async -> [PhotoDetail]? {
        await run(["-"], input: photoStart)
    }

    public func read(file: URL) async -> [PhotoDetail]? {
        await run([file.path(percentEncoded: false)], input: nil)
    }

    private func run(_ target: [String], input: Data?) async -> [PhotoDetail]? {
        let path = path
        return await Task.detached {
            signal(SIGPIPE, SIG_IGN)  // exiftool stops reading once it has the tags.
            let p = Process(), out = Pipe(), stdin = Pipe()
            p.executableURL = URL(filePath: path)
            p.arguments = ["-json"] + Self.tags.map { "-" + $0 } + target
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = input == nil ? FileHandle.nullDevice : stdin
            guard (try? p.run()) != nil else { return nil }
            if let input {
                Thread.detachNewThread {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                }
            }
            let data = (try? out.fileHandleForReading.readToEnd()) ?? Data()
            p.waitUntilExit()
            return Self.parse(data)
        }.value
    }

    static func parse(_ json: Data) -> [PhotoDetail]? {
        guard let rows = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]], let row = rows.first
        else { return nil }
        let found = tags.compactMap { tag in row[tag].map { PhotoDetail(tag: tag, value: "\($0)") } }
        return found.isEmpty ? nil : found
    }
}

extension Counter {
    /// Counters a camera wrote into a photo when it was taken.
    public static func fromPhoto(_ details: [PhotoDetail]) -> [Counter] {
        let labels = [
            "ShutterCount": "Shutter count", "MechanicalShutterCount": "Mechanical shutter",
            "ImageCount": "Images taken",
        ]
        return details.compactMap { d in
            guard let label = labels[d.tag], let n = Int(d.value), n > 0 else { return nil }
            return Counter(label: label, value: n, precision: .exact, source: "Latest photo (\(d.tag))")
        }
    }
}
