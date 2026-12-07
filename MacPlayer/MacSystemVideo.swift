import AVFoundation
import IOKit
import OSLog
import SwiftUI

@MainActor
final class MacSystemVideo: ObservableObject {
    @Published private(set) var receiving = false
    @Published private(set) var status = String(localized: "Waiting for a USB capture card")
    private let capture = VideoProbe()
    private var unavailable = false
    private var attempt = UUID()
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "system-video")

    var session: AVCaptureSession { capture.session }
    var isActive: Bool { !unavailable && session.isRunning }

    static func cardConnected() -> Bool {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return false }
        matching["IOPropertyMatch"] = ["idVendor": 0x048d, "idProduct": 0x9335]
        let device = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard device != IO_OBJECT_NULL else { return false }
        IOObjectRelease(device)
        return true
    }

    func start() async -> Bool {
        unavailable = false
        receiving = false
        status = String(localized: "Checking for 4K60")
        // A previous direct session may still be handing the USB interface back to macOS.
        for _ in 0..<20 {
            if VideoProbe.connectedCaptureDevice() != nil { break }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return false }
        }
        guard VideoProbe.connectedCaptureDevice() != nil else {
            log.notice("Hagibis did not become available through AVFoundation")
            return false
        }
        guard await AVCaptureDevice.requestAccess(for: .video), !Task.isCancelled else { return false }

        let currentAttempt = UUID()
        attempt = currentAttempt
        capture.setReceiver { [weak self] event in
            Task { @MainActor in
                guard let self, self.attempt == currentAttempt else { return }
                self.receive(event)
            }
        }
        capture.refresh()
        for _ in 0..<80 {
            if receiving || unavailable { break }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return false }
        }
        return receiving && !unavailable
    }

    func stop() async {
        attempt = UUID()
        receiving = false
        status = String(localized: "Waiting for a USB capture card")
        await capture.stop()
    }

    private func receive(_ event: VideoProbe.Event) {
        switch event {
        case .frame(_, let format, let width, let height, _, _, _, _, _, _):
            let pixelFormat = pixelName(format)
            log.notice("System capture: \(width, privacy: .public)×\(height, privacy: .public) \(pixelFormat, privacy: .public)")
            receiving = true
            let mode = height == 2160 ? "2160p60" : "1080p60"
            status = String(localized: "Hagibis 4K · \(mode) · \(pixelFormat) · SDR")
        case .device(_, let modes, let preferred):
            if let selection = modes.first(where: { $0.id == preferred }) {
                log.notice("Requesting system camera mode \(selection.label, privacy: .public)")
            }
        case .rate(let count, let duration):
            let fps = Double(count - 1) / duration
            log.notice("System capture measured \(fps, format: .fixed(precision: 2), privacy: .public) fps")
        case .failure(let reason):
            receiving = false
            unavailable = true
            log.notice("System capture unavailable: \(reason, privacy: .public)")
        case .absent:
            receiving = false
            unavailable = true
        case .fallback:
            log.notice("Falling back to system 1080p60")
            receiving = false
            status = String(localized: "Switching to 1080p60")
        case .reading:
            break
        }
    }
}

struct MacSystemPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let fill: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        if #available(macOS 26, *) { layer.preferredDynamicRange = .standard }
        view.wantsLayer = true
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer as? AVCaptureVideoPreviewLayer else { return }
        layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }
}
