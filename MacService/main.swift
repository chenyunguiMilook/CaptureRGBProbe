import Foundation
import Security

private final class USBWorker {
    static let shared = USBWorker()
    private let lock = NSLock()
    private var occupied = false
    let queue = DispatchQueue(label: "CaptureRGBProbe.USB")

    func claim() -> Bool {
        lock.withLock {
            guard !occupied else { return false }
            occupied = true
            return true
        }
    }

    func release() {
        lock.withLock { occupied = false }
    }
}

private final class CaptureRequest: NSObject, CaptureRGBUSBServiceAPI {
    private let owner: uid_t
    private let lock = NSLock()
    private var control: OpaquePointer?
    private var invalidated = false

    init(owner: uid_t) {
        self.owner = owner
    }

    func startCapture(_ file: FileHandle, includeAudio: Bool, reply: @escaping (Int32) -> Void) {
        start(file, includeAudio: includeAudio, p010: false, reply: reply)
    }

    func startP010Capture(_ file: FileHandle, reply: @escaping (Int32) -> Void) {
        start(file, includeAudio: true, p010: true, reply: reply)
    }

    private func start(_ file: FileHandle, includeAudio: Bool, p010: Bool, reply: @escaping (Int32) -> Void) {
        let descriptor = file.fileDescriptor
        guard let mapping = CaptureMapCaptureFile(descriptor, owner) else {
            reply(EINVAL)
            return
        }
        guard USBWorker.shared.claim() else {
            CaptureUnmapCaptureFile(mapping)
            reply(EBUSY)
            return
        }
        let session = lock.withLock {
            guard !invalidated, control == nil, let token = CaptureNewUSBControl() else {
                return nil as OpaquePointer?
            }
            control = token
            return token
        }
        guard let session else {
            CaptureUnmapCaptureFile(mapping)
            USBWorker.shared.release()
            reply(EBUSY)
            return
        }
        CapturePrepareUSB(mapping)
        reply(0)
        USBWorker.shared.queue.async { [self] in
            CaptureRunUSB(session, mapping, includeAudio, p010)
            lock.withLock {
                control = nil
                CaptureFreeUSBControl(session)
            }
            CaptureUnmapCaptureFile(mapping)
            USBWorker.shared.release()
        }
    }

    func cancel() {
        lock.withLock {
            invalidated = true
            if let control { CaptureStopUSB(control) }
        }
    }
}

private final class ServiceListener: NSObject, NSXPCListenerDelegate {
    private let clientRequirement: String

    init?(team: String) {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
        else { return nil }
        clientRequirement = "anchor apple generic and identifier \"\(capturePlayerIdentifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0 else { return false }
        let request = CaptureRequest(owner: connection.effectiveUserIdentifier)
        connection.setCodeSigningRequirement(clientRequirement)
        connection.exportedInterface = NSXPCInterface(with: CaptureRGBUSBServiceAPI.self)
        connection.exportedObject = request
        connection.invalidationHandler = { request.cancel() }
        connection.resume()
        return true
    }
}

private func signingTeam() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
          let values = information as? [String: Any]
    else { return nil }
    return values[kSecCodeInfoTeamIdentifier as String] as? String
}

guard let team = signingTeam(), let delegate = ServiceListener(team: team) else {
    fputs("CaptureUSBHelper requires an Apple team signature.\n", stderr)
    exit(1)
}
let listener = NSXPCListener(machServiceName: captureServiceName)
listener.delegate = delegate
listener.resume()
dispatchMain()
