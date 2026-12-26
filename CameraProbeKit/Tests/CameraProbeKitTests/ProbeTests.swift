import Foundation
import Testing
@testable import CameraProbeKit

struct FakePhotos: PhotoReader {
    var details: [PhotoDetail] = [PhotoDetail(tag: "ShutterCount", value: "23456"), PhotoDetail(tag: "LensModel", value: "Z 24-70")]
    func read(_ start: Data) async -> [PhotoDetail]? {
        String(decoding: start, as: UTF8.self) == "photo 2" ? details : nil
    }
}

func probe(_ camera: SimulatedCamera, deep: Bool = false, photos: (any PhotoReader)? = nil) async throws -> CameraReport {
    var o = Probe.Options()
    o.deep = deep
    return try await Probe(transport: camera, usbVendor: camera.usbVendor, options: o, photoReader: photos).run()
}

@Suite struct Cameras {
    @Test func canonReadsRoundedCounters() async throws {
        let camera = SimulatedCamera.canonR7()
        let r = try await probe(camera)
        #expect(r.brand == .canon && r.model == "Canon EOS R7")
        #expect(r.counters.map(\.label) == ["Mechanical shutter", "All releases"])
        #expect(r.counters.map(\.value) == [42_000, 61_000])
        #expect(r.counters.allSatisfy { $0.precision == .roundedUp(step: 1000) })
        #expect(r.battery == "75%")
        #expect(r.lens == "RF100-500mm F4.5-7.1 L IS USM")
        #expect(abs((r.clock?.offsetSeconds ?? 0) + 95) <= 2)
        #expect(r.properties.first { $0.code == 0xD101 }?.value == "f/2.8")
        #expect(r.properties.first { $0.code == 0xD102 }?.value == "1/1000 s")
        #expect(r.properties.first { $0.code == 0xD103 }?.value == "1600")
        #expect(r.storage.first?.freeImages == 2412)
    }

    @Test func canonIsPutBackAndNeverAskedForTheOldCounter() async throws {
        let camera = SimulatedCamera.canonR7()
        _ = try await probe(camera, deep: true)
        let sent = await camera.received
        #expect(sent.last { $0.operation == 0x9115 }?.parameters == [0])
        #expect(!sent.contains { $0.operation == 0x9114 }, "PC-link mode wasn't needed")
        #expect(!sent.contains { $0.parameters.contains(0xD1AC) })
        #expect(sent.contains { $0.parameters == [0xD169] }, "deep read asks for advertised properties")
    }

    @Test func fujiUnpacksTheShotCount() async throws {
        let r = try await probe(.fujiXT3())
        #expect(r.counters.map(\.value) == [18_342])
        #expect(r.battery == "88%" && r.lens == "XF16-55mmF2.8 R LM WR")
        #expect(abs(r.clock?.offsetSeconds ?? 99) <= 2)
        #expect(r.properties.first { $0.code == 0x5007 }?.allowed == "f/2.8, f/4, f/5.6")
    }

    @Test func nikonUsesTheNewestPhotoNotTheNewestFile() async throws {
        let r = try await probe(.nikonZ6(), photos: FakePhotos())
        #expect(r.counters.map(\.value) == [23_456])
        #expect(r.lens == "Z 24-70")
        #expect(r.properties.contains { $0.code == 0xD0E0 }, "vendor list was read")
    }

    @Test func sonyHandlesTheSecondList() async throws {
        let r = try await probe(.sonyA7())
        #expect(r.properties.map(\.code) == [0x5007, 0xD218])
        #expect(r.properties[0].allowed == "f/2.8, f/4, f/5.6")
        #expect(r.battery == "73%")
        #expect(r.counters.isEmpty && !r.notes.isEmpty, "says so when there is no count")
    }

    @Test func unknownBrandStillGetsAReport() async throws {
        let camera = SimulatedCamera(title: "X", usbVendor: 0x9999, handlers: [
            0x1001: SimulatedCamera.respond(Build.deviceInfo("Acme", "One", "1", "7", operations: [0x1001, 0x1014], properties: [0x5001])),
            0x1014: SimulatedCamera.respond(Build.property(0x5001, type: 2, value: Data([50]))),
        ])
        let r = try await probe(camera)
        #expect(r.brand == .other && r.model == "One" && r.battery == "50%" && r.counters.isEmpty)
    }

    @Test func aFrozenCameraIsLeftAlone() async throws {
        let good = SimulatedCamera.fujiXT3()
        let camera = SimulatedCamera(title: "X", usbVendor: 0x04CB, handlers: [
            0x1001: await good.handlers[0x1001]!, 0x1004: { _ in throw PTPError.timeout(0x1004) },
        ])
        let r = try await probe(camera)
        #expect(await camera.received.count == 2, "nothing is sent after a timeout")
        #expect(r.model == "X-T3" && r.notes.contains { $0.contains("Reading incomplete") })
    }

    @Test func malformedDataNeverCrashes() async throws {
        let full = Build.deviceInfo("FUJIFILM", "X-T3", "1", "2", operations: [0x1001, 0x1014], properties: [0x5001])
        for n in 0..<full.count { _ = try? DeviceInfo(full.prefix(n)) }
        let prop = Build.property(0x5007, type: 4, value: Build.bytes(UInt16(280)), form: Data([2]) + Build.bytes(UInt16(3), 280, 400, 560))
        for n in 0..<prop.count { _ = try? PropertyDescription(prop.prefix(n)) }
        var v: [UInt16: [UInt8]] = [:], o: [UInt16: Int] = [:]
        let events = Build.canonEvents([(0xD167, Build.bytes(UInt32(16), 1, 2, 3))])
        for n in 0..<events.count { _ = Probe.parseCanonEvents(events.prefix(n), &v, &o) }
        #expect(throws: PTPError.truncated) { var r = ByteReader(Data([255, 255, 255, 255])); _ = try r.array(UInt32.self) }
    }
}

@Suite struct Safety {
    @Test func onlyKnownReadCommandsPass() {
        // Shutter release, delete, format, set property, send object, power down, Canon set property.
        for op: UInt16 in [0x100E, 0x100B, 0x100F, 0x1016, 0x100C, 0x100D, 0x1013, 0x9110, 0x910F, 0x9205, 0x9207] {
            #expect(throws: PTPError.self) { try ReadOnlyGate.check(PTPCommand(op), brand: .canon) }
        }
        #expect(throws: PTPError.self) { try ReadOnlyGate.check(PTPCommand(0x9127, 0xD1AC), brand: .canon) }
        #expect(throws: PTPError.self) { try ReadOnlyGate.check(PTPCommand(0x9115, 5), brand: .canon) }
        #expect(throws: PTPError.self) { try ReadOnlyGate.check(PTPCommand(0x9201, 1), brand: .panasonic) }
        #expect(throws: Never.self) { try ReadOnlyGate.check(PTPCommand(0x9127, 0xD167), brand: .canon) }
    }

    @Test func nikonsThatCrashAreSkipped() {
        #expect(Probe.crashesOnVendorList("J1") && Probe.crashesOnVendorList("NIKON V1"))
        #expect(!Probe.crashesOnVendorList("Z 6") && !Probe.crashesOnVendorList("J3"))
    }
}

@Suite struct Decoding {
    @Test func canonCodes() {
        #expect(Decode.canonAperture(0x28) == "f/4" && Decode.canonAperture(0x30) == "f/5.6")
        #expect(Decode.canonShutter(0x38) == "1 s" && Decode.canonShutter(0x98) == "1/4000 s" && Decode.canonShutter(0x10) == "30 s")
        #expect(Decode.canonISO(0x48) == "100" && Decode.canonISO(0) == "Auto" && Decode.canonISO(0x53) == "250")
        #expect(Decode.canonShutter(0xFF) == nil)
    }

    @Test func fujiXM5IsNotShifted() {
        #expect(Decode.fujiShots(930, model: "X-M5") == 930)
        #expect(Decode.fujiShots(930 << 16, model: "X-T3") == 930)
    }

    @Test func counterOrderDoesNotMatter() {
        let a = Decode.canonReleaseCounter([UInt8](Build.bytes(UInt32(16), 1, 45_000, 43_000)))
        #expect(a?.low == 43_000 && a?.high == 45_000)
        #expect(Decode.canonReleaseCounter([1, 2, 3]) == nil)
    }

    @Test func clockAcrossTimeZones() {
        let zone = TimeZone(secondsFromGMT: -5 * 3600)!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Decode.canonClock(UInt32(1_800_000_000 - 5 * 3600 + 60), now: now, zone: zone).offsetSeconds == 60)
    }

    @Test func repliesInEitherOrder() throws {
        let response = Build.bytes(UInt32(12)) + Build.bytes(UInt16(3), 0x2001) + Build.bytes(UInt32(9))
        let wrapped = Build.bytes(UInt32(14)) + Build.bytes(UInt16(2), 0x1004) + Build.bytes(UInt32(9)) + Data([1, 2])
        for (a, b) in [(Data([1, 2]), response), (response, Data([1, 2])), (wrapped, response)] {
            #expect(try PTPReply(buffers: a, b, operation: 0x1004) == PTPReply(data: Data([1, 2])))
        }
        #expect(throws: PTPError.self) { try PTPReply(buffers: Data(), Data(), operation: 0x1004) }
    }

    @Test func photoTags() {
        let d = ExifTool.parse(Data(#"[{"SourceFile":"-","ShutterCount":1234,"Model":"NIKON Z 6"}]"#.utf8))
        #expect(d?.map(\.tag) == ["Model", "ShutterCount"])
        #expect(Counter.fromPhoto(d ?? []).first?.value == 1234)
        #expect(ExifTool.parse(Data("[]".utf8)) == nil)
    }
}
