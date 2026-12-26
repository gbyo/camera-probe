import Foundation

public struct Probe: Sendable {
    public struct Options: Sendable {
        /// Also ask a Canon for every property it says it supports, not just the ones it volunteers.
        public var deep = false
        public var readLatestPhoto = true
        public init() {}
    }

    let gate: ReadOnlyGate
    let usbVendor: Int
    let options: Options
    let photoReader: (any PhotoReader)?
    let progress: @Sendable (String) -> Void

    public init(transport: any PTPTransport, usbVendor: Int = 0, options: Options = Options(),
                photoReader: (any PhotoReader)? = ExifTool(),
                progress: @escaping @Sendable (String) -> Void = { _ in }) {
        gate = ReadOnlyGate(transport)
        self.usbVendor = usbVendor
        self.options = options
        self.photoReader = photoReader
        self.progress = progress
    }

    /// Throws only if the camera can't even say what it is. Later failures become notes in the report.
    public func run() async throws -> CameraReport {
        progress("Identifying the camera")
        let first = try await gate.send(PTPCommand(0x1001), brand: .other)
        guard first.isOK else { throw PTPError.transport("The camera refused to identify itself (\(hex(first.code))).") }
        let info = try DeviceInfo(first.data)

        var report = CameraReport()
        report.brand = Brand(usbVendor: usbVendor, manufacturer: info.manufacturer)
        report.manufacturer = info.manufacturer
        report.model = info.model
        report.firmware = info.version
        report.serial = info.serial
        report.operations = info.operations.map { hex($0) }

        do {
            progress("Reading storage")
            let storageIDs = try await readStorage(info, &report)
            progress("Reading settings")
            switch report.brand {
            case .canon where info.operations.contains(0x9116): try await readCanon(info, &report)
            case .sony where info.operations.contains(0x9209): try await readSony(&report)
            default: try await readStandard(info, &report)
            }
            if options.readLatestPhoto, !storageIDs.isEmpty {
                progress("Checking the latest photo")
                try await readPhoto(info, &report)
            }
        } catch {
            report.notes.append("Stopped early: \(error.localizedDescription)")
        }
        if report.counters.isEmpty { report.notes.append(Self.noCounterNote(report.brand)) }
        report.properties.sort { $0.code < $1.code }
        report.log = await gate.log
        return report
    }

    static func noCounterNote(_ brand: Brand) -> String {
        switch brand {
        case .nikon, .pentax: "No shutter count found. This brand writes it into each photo, so take one and read again."
        case .sony: "No shutter count found. Many Sony cameras write it into each photo: set USB mode to MTP, or drop in a photo straight from the card."
        case .panasonic, .olympus: "No shutter count found. This brand usually shows it only in a hidden service menu on the camera."
        default: "This camera didn't report a shutter count."
        }
    }

    private func ask(_ op: UInt16, _ parameters: [UInt32] = [], _ brand: Brand) async throws -> Data? {
        var c = PTPCommand(op)
        c.parameters = parameters
        let reply = try await gate.send(c, brand: brand)
        return reply.isOK ? reply.data : nil
    }

    // MARK: Any camera

    private func readStorage(_ info: DeviceInfo, _ report: inout CameraReport) async throws -> [UInt32] {
        guard info.operations.contains(0x1004), let data = try await ask(0x1004, [], report.brand) else { return [] }
        var r = ByteReader(data)
        // The low half is zero for an empty slot.
        let ids = ((try? r.array(UInt32.self)) ?? []).filter { $0 & 0xFFFF != 0 }
        for id in ids where info.operations.contains(0x1005) {
            if let d = try await ask(0x1005, [id], report.brand), let s = try? StorageRecord(id: id, d) {
                report.storage.append(s)
            }
        }
        return ids
    }

    private func readStandard(_ info: DeviceInfo, _ report: inout CameraReport) async throws {
        var codes = info.properties
        if report.brand == .nikon, info.operations.contains(0x90CA), !Self.crashesOnVendorList(info.model),
           let d = try await ask(0x90CA, [], .nikon) {
            var r = ByteReader(d)
            codes += (try? r.array(UInt16.self)) ?? []
        }
        if report.brand == .fujifilm {
            // Fujis answer for these without listing them.
            codes += [0xD153, 0xD154, 0xD155, 0xD242, 0xD310, 0xD36A, 0xD36B, 0xD36D]
        }
        guard info.operations.contains(0x1014) else {
            report.notes.append("This camera doesn't offer its settings over USB.")
            return
        }
        var seen = Set<UInt16>()
        for code in codes where seen.insert(code).inserted {
            guard let d = try await ask(0x1014, [UInt32(code)], report.brand),
                  let p = try? PropertyDescription(d) else { continue }
            add(p, &report)
        }
    }

    /// The Nikon V1, J1 and J2 crash when asked for their vendor list.
    static func crashesOnVendorList(_ model: String) -> Bool {
        ["V1", "J1", "J2"].contains { model == $0 || model.hasSuffix(" " + $0) }
    }

    private func add(_ p: PropertyDescription, _ report: inout CameraReport) {
        let name = Naming.name(p.code, brand: report.brand)
        let value = Decode.standard(p.code, p.current)
        var allowed: String?
        if !p.allowed.isEmpty { allowed = p.allowed.map { Decode.standard(p.code, $0) }.joined(separator: ", ") }
        else if let r = p.range { allowed = "\(r.min.text) to \(r.max.text), step \(r.step.text)" }
        report.properties.append(PropertyRecord(
            code: p.code, name: name ?? "Unknown", group: Naming.group(name), value: value,
            rawHex: nil, writable: p.writable, allowed: allowed))

        switch (p.code, report.brand) {
        case (0x5001, _):
            if let n = p.current.number, (0...100).contains(n) { report.battery = "\(n)%" }
        case (0x5011, _):
            if case .string(let s) = p.current { report.clock = Decode.ptpClock(s, now: Date()) }
        case (0xD218, .sony):
            if let n = p.current.number, (0...100).contains(n) { report.battery = "\(n)%" }
        case (0xD310, .fujifilm):
            if let n = p.current.number, n > 0 {
                report.counters.append(Counter(label: "Shutter count", value: Decode.fujiShots(n, model: report.model),
                                               precision: .exact, source: "Camera (0xD310)"))
            }
        case (0xD36D, .fujifilm):
            if case .string(let s) = p.current, !s.isEmpty { report.lens = s }
        default: break
        }
    }

    // MARK: Canon

    private func readCanon(_ info: DeviceInfo, _ report: inout CameraReport) async throws {
        var values: [UInt16: [UInt8]] = [:]
        var options: [UInt16: Int] = [:]
        var remote = false
        _ = try await ask(0x9115, [1], .canon)
        do {
            try await drainCanon(&values, &options)
            if values.isEmpty, info.operations.contains(0x9114),
               info.model.contains("EOS"), !info.model.contains("EOS M") {
                // Some bodies only talk in PC-link mode. EOS M and PowerShots would extend the lens.
                remote = true
                _ = try await ask(0x9114, [1], .canon)
                try await drainCanon(&values, &options)
            }
            if info.operations.contains(0x9127) {
                var wanted: [UInt16] = [0xD167, 0xD115, 0xD1D0, 0xD1D1, 0xD1AF]
                if self.options.deep, info.operations.contains(0x9108), let d = try await ask(0x9108, [], .canon) {
                    var r = ByteReader(d, at: 4)
                    _ = try? r.array(UInt32.self)
                    wanted += ((try? r.array(UInt32.self)) ?? []).compactMap { UInt16(exactly: $0) }
                }
                var seen = Set<UInt16>([0xD1AC])
                for code in wanted where values[code] == nil && seen.insert(code).inserted {
                    _ = try await ask(0x9127, [UInt32(code)], .canon)
                }
                try await drainCanon(&values, &options)
            }
        } catch {
            await restoreCanon(remote: remote)
            apply(values, options, &report)
            throw error
        }
        await restoreCanon(remote: remote)
        apply(values, options, &report)
        if values.isEmpty { report.notes.append("The camera didn't share its settings. Check that it isn't connected to EOS Utility.") }
    }

    private func restoreCanon(remote: Bool) async {
        _ = try? await gate.send(PTPCommand(0x9115, 0), brand: .canon)
        if remote { _ = try? await gate.send(PTPCommand(0x9114, 0), brand: .canon) }
    }

    private func drainCanon(_ values: inout [UInt16: [UInt8]], _ options: inout [UInt16: Int]) async throws {
        var quiet = 0
        for _ in 0..<40 {
            let data = try await ask(0x9116, [], .canon) ?? Data()
            let found = Self.parseCanonEvents(data, &values, &options)
            quiet = found == 0 ? quiet + 1 : 0
            if quiet == 2 { return }
            if quiet == 1 { try await Task.sleep(for: .milliseconds(150)) }
        }
    }

    /// Records are [size, type, body]; a type of 0 ends the list. Returns how many records were read.
    static func parseCanonEvents(_ data: Data, _ values: inout [UInt16: [UInt8]], _ options: inout [UInt16: Int]) -> Int {
        var r = ByteReader(data)
        var count = 0
        while r.remaining >= 8 {
            guard let size = try? r.integer(UInt32.self), let type = try? r.integer(UInt32.self),
                  type != 0, size >= 8, let body = try? r.take(Int(size) - 8) else { break }
            count += 1
            var b = ByteReader(Data(body))
            guard type == 0xC189 || type == 0xC18A, let wide = try? b.integer(UInt32.self),
                  let code = UInt16(exactly: wide) else { continue }
            if type == 0xC189 {
                values[code] = Array(body.dropFirst(4))
            } else if (try? b.integer(UInt32.self)) != nil, let n = try? b.integer(UInt32.self) {
                options[code] = Int(n)
            }
        }
        return count
    }

    private func apply(_ values: [UInt16: [UInt8]], _ options: [UInt16: Int], _ report: inout CameraReport) {
        let strings: Set<UInt16> = [0xD115, 0xD1D0, 0xD1D1, 0xD1AF, 0xD1D8, 0xD125]
        for (code, raw) in values {
            let name = Naming.name(code, brand: .canon)
            var r = ByteReader(Data(raw))
            let small: Int? = switch raw.count {
            case 1: Int(raw[0])
            case 2: (try? r.integer(UInt16.self)).map(Int.init)
            case 4: (try? r.integer(UInt32.self)).map(Int.init)
            default: nil
            }
            var value: String
            if strings.contains(code) { value = Decode.canonString(raw) }
            else if let small { value = String(small) }
            else { value = "\(raw.count) bytes" }

            if let small {
                switch code {
                case 0xD101: value = Decode.canonAperture(small) ?? value
                case 0xD102: value = Decode.canonShutter(small) ?? value
                case 0xD103: value = Decode.canonISO(small) ?? value
                case 0xD111:
                    value = Decode.canonBattery(small)
                    report.battery = value
                case 0xD113:
                    let clock = Decode.canonClock(UInt32(truncatingIfNeeded: small), now: Date())
                    value = clock.cameraTime
                    report.clock = clock
                case 0xD1AC where small > 0:
                    report.counters.append(Counter(label: "Shutter count", value: small, precision: .exact,
                                                   source: "Camera (0xD1AC)"))
                default: break
                }
            }
            if code == 0xD1D8, !value.isEmpty { report.lens = value }
            if code == 0xD1AF, !value.isEmpty { report.serial = value }
            if code == 0xD167, let c = Decode.canonReleaseCounter(raw) {
                func counter(_ label: String, _ n: Int) -> Counter {
                    Counter(label: label, value: n, precision: .roundedUp(step: 1000), source: "Camera (0xD167)")
                }
                if c.low == c.high {
                    value = "≤ \(c.high.formatted())"
                    report.counters.append(counter("Shutter count", c.high))
                } else {
                    value = "≤ \(c.low.formatted()) and ≤ \(c.high.formatted())"
                    report.counters += [counter("Mechanical shutter", c.low), counter("All releases", c.high)]
                    report.notes.append("Canon sends two counters without labels. The smaller is shown as mechanical because total releases can't be lower.")
                }
            }
            report.properties.append(PropertyRecord(
                code: code, name: name ?? "Unknown", group: Naming.group(name), value: value,
                rawHex: raw.hexText, writable: nil, allowed: options[code].map { "\($0) choices" }))
        }
    }

    // MARK: Sony

    private func readSony(_ report: inout CameraReport) async throws {
        _ = try await ask(0x9201, [1, 0, 0], .sony)
        _ = try await ask(0x9201, [2, 0, 0], .sony)
        for attempt in 0..<3 {
            if let d = try await ask(0x9202, [0x12C, 1], .sony), d.count > 2 { break }
            if attempt < 2 { try await Task.sleep(for: .milliseconds(200)) }
        }
        _ = try await ask(0x9201, [3, 0, 0], .sony)
        guard let data = try await ask(0x9209, [], .sony), data.count > 8 else {
            report.notes.append("The camera didn't share its settings. Set its USB mode to PC Remote.")
            return
        }
        var r = ByteReader(data, at: 8)
        while r.remaining > 6 {
            guard let p = try? PropertyDescription(&r, sony: true) else {
                report.notes.append("Some settings use a format this app doesn't know yet, so the list is incomplete.")
                break
            }
            add(p, &report)
        }
    }

    // MARK: Latest photo

    private func readPhoto(_ info: DeviceInfo, _ report: inout CameraReport) async throws {
        guard [0x1007, 0x1008, 0x101B].allSatisfy(info.operations.contains) else { return }
        guard let photoReader else {
            report.notes.append("Install exiftool to also read what the camera writes into photos.")
            return
        }
        guard let data = try await ask(0x1007, [0xFFFF_FFFF, 0, 0], report.brand) else { return }
        var r = ByteReader(data)
        let handles = (try? r.array(UInt32.self)) ?? []
        // Order isn't promised, so look at the end of the list and at the highest numbers.
        let candidates = Set(handles.suffix(25) + handles.sorted().suffix(25))
        let photos: Set = ["jpg", "jpeg", "hif", "heic", "cr2", "cr3", "nef", "nrw", "arw", "raf", "orf", "rw2", "pef", "dng"]
        var newest: (handle: UInt32, date: String, name: String)?
        for h in candidates.sorted() {
            guard let d = try await ask(0x1008, [h], report.brand), let o = try? ObjectInfo(d),
                  photos.contains((o.filename as NSString).pathExtension.lowercased()) else { continue }
            if newest == nil || (o.captureDate, o.filename) >= (newest!.date, newest!.name) {
                newest = (h, o.captureDate, o.filename)
            }
        }
        // The tags sit at the start of the file; the picture itself isn't needed.
        guard let newest, let start = try await ask(0x101B, [newest.handle, 0, 1 << 20], report.brand),
              let details = await photoReader.read(start) else { return }
        report.photo = details
        let direct = Set(report.counters.map(\.label))
        report.counters += Counter.fromPhoto(details).filter { !direct.contains($0.label) }
        func tag(_ t: String) -> String? { details.first { $0.tag == t }?.value }
        report.lens = report.lens ?? tag("LensModel") ?? tag("LensID")
    }
}
