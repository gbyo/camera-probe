import CameraProbeKit
import Foundation
import ImageCaptureCore

/// Lets a non-Sendable framework object hop to the main actor, the only place it is ever used.
private struct Hop<T>: @unchecked Sendable { let value: T }

/// One USB camera, reached through macOS's own camera service, so no driver or helper has to be stopped.
@MainActor
final class USBCamera: NSObject, PTPTransport {
    let device: ICCameraDevice
    private var pending: [UUID: CheckedContinuation<PTPReply, any Error>] = [:]
    private var hasAnswered = false

    init(_ device: ICCameraDevice) {
        self.device = device
        super.init()
        device.delegate = self
    }

    var speaksPTP: Bool { device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) }

    /// How far macOS is with listing the card, until the camera has answered once.
    var cardListingPercent: Int? { hasAnswered ? nil : Int(device.contentCatalogPercentCompleted) }

    func open() async throws {
        guard !device.hasOpenSession else { return }
        let hop = Hop(value: device)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            hop.value.requestOpenSession(options: nil) { @Sendable error in
                if let error {
                    c.resume(throwing: PTPError.transport("Unable to connect: \(error.localizedDescription). Quit other camera apps and try again."))
                } else { c.resume() }
            }
        }
    }

    func close() {
        if device.hasOpenSession { device.requestCloseSession() }
    }

    func transact(_ command: PTPCommand) async throws -> PTPReply {
        let id = UUID(), operation = command.operation
        // macOS lists the whole card before it passes on any command, so the first answer can take minutes.
        let limit: Duration = hasAnswered ? .seconds(15) : .seconds(300)
        let timer = Task {
            try await Task.sleep(for: limit)
            finish(id, .failure(PTPError.timeout(operation)))
        }
        defer { timer.cancel() }
        let reply = try await withCheckedThrowingContinuation { c in
            pending[id] = c
            device.requestSendPTPCommand(command.container, outData: nil) { @Sendable data, response, error in
                let result: Result<PTPReply, any Error> = if let error {
                    .failure(PTPError.transport(error.localizedDescription))
                } else {
                    Result { try PTPReply(buffers: data, response, operation: operation) }
                }
                Task { @MainActor in self.finish(id, result) }
            }
        }
        hasAnswered = true
        return reply
    }

    /// Whichever comes first wins: the answer, the timeout or an unplugged cable.
    private func finish(_ id: UUID, _ result: Result<PTPReply, any Error>) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    func disconnected() {
        for id in Array(pending.keys) { finish(id, .failure(PTPError.disconnected)) }
    }
}

extension USBCamera: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    nonisolated func didRemove(_ device: ICDevice) { Task { @MainActor in disconnected() } }
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// Watches for cameras being plugged in and unplugged.
@MainActor
final class USBWatcher: NSObject, ICDeviceBrowserDelegate {
    private let browser = ICDeviceBrowser()
    var added: (USBCamera) -> Void = { _ in }
    var removed: (ICDevice) -> Void = { _ in }

    func start() {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        let hop = Hop(value: device)
        Task { @MainActor in
            // iPhones and iPads also show up as cameras.
            guard let camera = hop.value as? ICCameraDevice, camera.usbVendorID != 0x05AC else { return }
            added(USBCamera(camera))
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let hop = Hop(value: device)
        Task { @MainActor in removed(hop.value) }
    }
}
