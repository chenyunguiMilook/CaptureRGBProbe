import Foundation
import ServiceManagement
import Security
import OSLog

final class MacCaptureRegion: @unchecked Sendable {
    let file: FileHandle
    let memory: UnsafeMutablePointer<MacCaptureMemory>

    init?() {
        let descriptor = CaptureCreateCaptureFile()
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let memory = CaptureMapCaptureFile(descriptor, getuid()) else { return nil }
        self.file = file
        self.memory = memory
    }

    deinit {
        CaptureUnmapCaptureFile(memory)
    }

    func copyFrame(previous: UInt64, destination: UnsafeMutableRawPointer, capacity: Int) -> UInt64 {
        withUnsafePointer(to: &memory.pointee.video) {
            CaptureCopyLatestFrame($0, previous, destination, capacity)
        }
    }
}

@MainActor
final class MacUSBSession: ObservableObject {
    let region = MacCaptureRegion()
    @Published private(set) var status = String(localized: "Waiting for XRGB24")
    @Published private(set) var needsSetup = false
    @Published private(set) var streaming = false
    @Published private(set) var hdr = false

    private let service = SMAppService.daemon(plistName: captureServiceName + ".plist")
    private var connection: NSXPCConnection?
    private var requestAccepted = false
    private var retryAfter: Date = .distantPast
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "usb")
    private var waitingStatus: String {
        hdr ? String(localized: "Waiting for P010") : String(localized: "Waiting for XRGB24")
    }

    func setup() {
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            try service.register()
        } catch {
            status = String(localized: "Could not enable the capture service")
            log.error("Registering capture service: \(error.localizedDescription, privacy: .public)")
        }
        refresh(hdr: hdr)
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func refresh(hdr requestedHDR: Bool) {
        if hdr != requestedHDR {
            let switching = connection != nil
            stop()
            hdr = requestedHDR
            status = waitingStatus
            retryAfter = switching ? Date().addingTimeInterval(0.4) : .distantPast
        }
        needsSetup = service.status != .enabled
        if needsSetup {
            status = service.status == .requiresApproval
                ? String(localized: "Allow CaptureRGBProbe to run in the background in System Settings.")
                : String(localized: "Enable the capture service for direct USB access.")
            streaming = false
            stop()
            return
        }
        guard let region else {
            status = String(localized: "Could not allocate the playback buffer")
            return
        }
        if connection == nil, Date() >= retryAfter {
            connect(region: region)
        }
        guard requestAccepted else { return }
        var error: Int32 = 0
        var peak: UInt32 = 0
        let state = CaptureGetServiceState(region.memory, &error, &peak)
        switch UInt32(bitPattern: state) {
        case CaptureServiceStreaming.rawValue:
            if !streaming {
                log.notice("Direct USB streaming ready, audio peak \(peak, privacy: .public)")
            }
            streaming = true
        case CaptureServiceError.rawValue:
            let code = error.formatted(.number.grouping(.never))
            status = String(localized: "Waiting for the capture card (USB \(code))")
            log.notice("USB capture returned \(error, privacy: .public)")
            stop()
            retryAfter = Date().addingTimeInterval(3)
        default:
            status = waitingStatus
            streaming = false
        }
    }

    func stop() {
        let lastConnection = connection
        connection = nil
        requestAccepted = false
        streaming = false
        lastConnection?.invalidate()
    }

    private func connect(region: MacCaptureRegion) {
        let newConnection = NSXPCConnection(machServiceName: captureServiceName, options: .privileged)
        newConnection.remoteObjectInterface = NSXPCInterface(with: CaptureRGBUSBServiceAPI.self)
        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            Task { @MainActor in
                guard let self, self.connection === newConnection else { return }
                self.connection = nil
                self.requestAccepted = false
                self.streaming = false
                self.retryAfter = Date().addingTimeInterval(2)
            }
        }
        newConnection.resume()
        connection = newConnection
        let proxy = newConnection.remoteObjectProxyWithErrorHandler { [weak self, weak newConnection] error in
            Task { @MainActor in
                guard let self, self.connection === newConnection else { return }
                self.log.error("Opening capture service: \(error.localizedDescription, privacy: .public)")
                self.retryAfter = Date().addingTimeInterval(2)
                self.stop()
            }
        }
        guard let service = proxy as? CaptureRGBUSBServiceAPI else {
            stop()
            return
        }
        let reply: (Int32) -> Void = { [weak self, weak newConnection] error in
            Task { @MainActor in
                guard let self, self.connection === newConnection else { return }
                if error == 0 {
                    self.requestAccepted = true
                    return
                }
                self.log.error("Capture service rejected request: \(error, privacy: .public)")
                self.retryAfter = Date().addingTimeInterval(2)
                self.stop()
            }
        }
        if hdr {
            service.startP010Capture(region.file, reply: reply)
        } else {
            service.startCapture(region.file, includeAudio: true, reply: reply)
        }
    }
}
