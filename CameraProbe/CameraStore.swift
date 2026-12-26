import CameraProbeKit
import Foundation
import ImageCaptureCore
import Observation

@MainActor @Observable
final class CameraItem: Identifiable {
    enum State: Equatable {
        case idle, reading(String), done, failed(String)
    }
    enum Source {
        case usb(USBCamera), simulated(SimulatedCamera), photo(URL)
    }

    let id = UUID()
    let title: String
    let source: Source
    var state = State.idle
    var report: CameraReport?

    init(title: String, source: Source) {
        self.title = title
        self.source = source
    }

    var isReading: Bool { if case .reading = state { true } else { false } }

    var subtitle: String {
        switch state {
        case .reading(let step): step + "…"
        case .failed: "Couldn't read"
        case .idle, .done:
            if let c = report?.counters.first { "\(c.valueText) shots" }
            else { switch source { case .usb: "USB"; case .simulated: "Simulated"; case .photo: "From a photo" } }
        }
    }

    var symbol: String { if case .photo = source { "photo" } else { "camera" } }

    func read(deep: Bool) async {
        guard !isReading else { return }
        state = .reading("Connecting")
        do {
            report = try await fetch(deep: deep)
            state = .done
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func fetch(deep: Bool) async throws -> CameraReport {
        var options = Probe.Options()
        options.deep = deep
        let progress: @Sendable (String) -> Void = { step in
            Task { @MainActor in if self.isReading { self.state = .reading(step) } }
        }
        switch source {
        case .usb(let camera):
            guard camera.speaksPTP else {
                throw PTPError.transport("This device only shares files, not camera details. Drop one of its photos onto the window instead.")
            }
            try await camera.open()
            let listing = Task {
                while let percent = camera.cardListingPercent {
                    if isReading { state = .reading("Waiting for macOS to list the card (\(percent)%)") }
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
            defer { listing.cancel(); camera.close() }
            return try await Probe(transport: camera, usbVendor: Int(camera.device.usbVendorID), options: options, progress: progress).run()
        case .simulated(let camera):
            return try await Probe(transport: camera, usbVendor: camera.usbVendor, options: options, progress: progress).run()
        case .photo(let url):
            guard let tool = ExifTool() else { throw PTPError.transport("Reading photos needs exiftool, which isn't installed.") }
            guard let details = await tool.read(file: url) else { throw PTPError.transport("No camera details were found in this file.") }
            func tag(_ t: String) -> String { details.first { $0.tag == t }?.value ?? "" }
            var r = CameraReport()
            r.brand = Brand(usbVendor: 0, manufacturer: tag("Make"))
            r.manufacturer = tag("Make")
            r.model = tag("Model")
            r.serial = tag("SerialNumber")
            r.firmware = [tag("FirmwareVersion"), tag("CanonFirmwareVersion"), tag("Software")].first { !$0.isEmpty } ?? ""
            r.lens = [tag("LensModel"), tag("LensID")].first { !$0.isEmpty }
            r.photo = details
            r.counters = Counter.fromPhoto(details).map {
                var c = $0; c.source = c.source.replacingOccurrences(of: "Latest photo", with: "This photo"); return c
            }
            if r.counters.isEmpty { r.notes = ["This photo doesn't contain a shutter count. Edited or exported copies lose it, so use an original from the card."] }
            return r
        }
    }
}

@MainActor @Observable
final class CameraStore {
    var items: [CameraItem] = []
    var selection: CameraItem.ID?
    var deepRead = false
    let isDemo = ProcessInfo.processInfo.arguments.contains("-demo")
    @ObservationIgnored private let watcher = USBWatcher()
    @ObservationIgnored private var started = false

    var selected: CameraItem? { items.first { $0.id == selection } }

    func start() {
        guard !started else { return }
        started = true
        if isDemo {
            for c in [SimulatedCamera.canonR7(), .fujiXT3(), .nikonZ6(), .sonyA7()] { add(CameraItem(title: c.title, source: .simulated(c))) }
            return
        }
        watcher.added = { [weak self] camera in
            self?.add(CameraItem(title: camera.device.name ?? "Camera", source: .usb(camera)))
        }
        watcher.removed = { [weak self] device in self?.remove(device) }
        watcher.start()
    }

    func read(_ item: CameraItem) {
        Task { await item.read(deep: deepRead) }
    }

    func addPhotos(_ urls: [URL]) {
        for url in urls { add(CameraItem(title: url.lastPathComponent, source: .photo(url)), select: true) }
    }

    private func add(_ item: CameraItem, select: Bool = false) {
        items.append(item)
        if select || selection == nil { selection = item.id }
        read(item)
    }

    private func remove(_ device: ICDevice) {
        items.removeAll { item in
            guard case .usb(let camera) = item.source, camera.device === device else { return false }
            camera.disconnected()
            // Keep what was read; only an empty entry disappears with its camera.
            return item.report == nil
        }
        if selected == nil { selection = items.first?.id }
    }
}
