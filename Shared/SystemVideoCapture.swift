import AVFoundation
#if os(macOS)
import OSLog
#endif

func pixelName(_ value: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    if bytes.allSatisfy({ (32...126).contains($0) }) {
        return String(decoding: bytes, as: UTF8.self)
    }
    return String(format: "0x%08X", value)
}

struct ProbeFormat: Identifiable {
    let id: Int
    let width: Int32
    let height: Int32
    let code: FourCharCode
    let maxFPS: Double
    let supports60: Bool

    var dimensions: String {
        "\(width.formatted(.number.grouping(.never)))×\(height.formatted(.number.grouping(.never)))"
    }

    func summary(fps: Double) -> String {
        "\(dimensions) · \(fps.formatted(.number.precision(.fractionLength(0...2)))) fps"
    }

    var label: String {
        let format = code == kCVPixelFormatType_422YpCbCr8_yuvs ? "YUY2" : pixelName(code)
        return "\(summary(fps: supports60 ? 60 : maxFPS)) · \(format)"
    }

    var is4K60: Bool { width == 3840 && height == 2160 && supports60 }
    var is1080p60: Bool { width == 1920 && height == 1080 && supports60 }

    var priority: Int {
        if is4K60 { return 20 + pixelFormatPriority }
        if is1080p60 { return 10 + pixelFormatPriority }
        return 0
    }

    private var pixelFormatPriority: Int {
        switch code {
        case kCVPixelFormatType_422YpCbCr8_yuvs: return 6
        case kCVPixelFormatType_422YpCbCr8: return 5
        case kCVPixelFormatType_24RGB, kCVPixelFormatType_24BGR: return 4
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: return 3
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return 2
        default: return 1
        }
    }
}

final class VideoProbe: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum HDR: Equatable { case none, pq, hlg }

    enum Event: Sendable {
        case absent, reading
        case device(String, [ProbeFormat], Int)
        case fallback(Int)
        case frame(FourCharCode, FourCharCode, Int, Int, String, String, String, HDR, Bool, Bool)
        case rate(Int, Double)
        case failure(String)
    }

    let session = AVCaptureSession()

    private let require4K60: Bool
    private let queue = DispatchQueue(label: "CaptureRGBProbe.video")
    private let output = AVCaptureVideoDataOutput()
    private var publish: (@Sendable (Event) -> Void)?
    private var device: AVCaptureDevice?
    private var firstPTS: Double?
    private var frames = 0
    private var measuredFPS: Double?
    private var fallbackCheck: DispatchWorkItem?
    private var lastFormatKey: String?
#if os(macOS)
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "system-video")
    private var systemFormatReady = false
#endif

    init(require4K60: Bool = false) {
        self.require4K60 = require4K60
        super.init()
    }

    static func connectedCaptureDevice() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
            .devices.first { $0.localizedName.localizedCaseInsensitiveContains("Hagibis") }
    }

    func setReceiver(_ receiver: @escaping @Sendable (Event) -> Void) {
        queue.async { self.publish = receiver }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.fallbackCheck?.cancel()
                self.fallbackCheck = nil
                self.publish = nil
                if self.session.isRunning { self.session.stopRunning() }
                self.session.beginConfiguration()
                for input in self.session.inputs { self.session.removeInput(input) }
                self.session.commitConfiguration()
                self.device = nil
                continuation.resume()
            }
        }
    }

    func refresh() {
        queue.async { self.configure() }
    }

    func select(_ index: Int) {
        queue.async {
            self.fallbackCheck?.cancel()
            self.fallbackCheck = nil
            self.useFormat(index)
        }
    }

    private func configure() {
        let available = Self.connectedCaptureDevice()
        if session.isRunning, let device, available?.uniqueID == device.uniqueID { return }
        fallbackCheck?.cancel()
        fallbackCheck = nil
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
#if os(macOS)
        var requestedFormat: Int?
#endif
        defer {
            session.commitConfiguration()
#if os(macOS)
            if let requestedFormat {
                // Starting a macOS session can reset the device to its session preset.
                session.startRunning()
                useFormat(requestedFormat)
            }
#else
            if device != nil { session.startRunning() }
#endif
        }
        for input in session.inputs { session.removeInput(input) }
        device = nil
        guard let available else {
            publish?(.absent)
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: available)
            guard session.canAddInput(input) else {
                publish?(.failure("Cannot add camera input"))
                return
            }
            session.addInput(input)
#if !os(macOS)
            session.sessionPreset = .inputPriority
#endif
            if !session.outputs.contains(output) {
                guard session.canAddOutput(output) else {
                    publish?(.failure("Cannot add native pixel buffer output"))
                    return
                }
                session.addOutput(output)
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [:]
                output.setSampleBufferDelegate(self, queue: queue)
            }
            let formats = available.formats.enumerated().map { index, format in
                let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                let ranges = format.videoSupportedFrameRateRanges
                return ProbeFormat(
                    id: index, width: dimensions.width, height: dimensions.height,
                    code: CMFormatDescriptionGetMediaSubType(format.formatDescription),
                    maxFPS: ranges.map(\.maxFrameRate).max() ?? 0,
                    supports60: ranges.contains { $0.minFrameRate <= 60.01 && $0.maxFrameRate >= 59.9 }
                )
            }
            guard let best = formats.max(by: { $0.priority < $1.priority }) else {
                publish?(.failure("No camera formats"))
                return
            }
            guard !require4K60 || best.is4K60 else {
                publish?(.failure("No 4K60 camera format"))
                return
            }
            device = available
            publish?(.device(available.localizedName, formats, best.id))
#if os(macOS)
            requestedFormat = best.id
#else
            useFormat(best.id)
            if !require4K60, best.is4K60,
               let fallback = formats.filter(\.is1080p60).max(by: { $0.priority < $1.priority }) {
                checkStartupRate(fallback: fallback.id)
            }
#endif
        } catch {
            publish?(.failure(error.localizedDescription))
        }
    }

    private func checkStartupRate(fallback: Int) {
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.fallbackCheck = nil
            guard self.frames == 0 || (self.measuredFPS ?? 60) < 55 else { return }
            self.publish?(.fallback(fallback))
            self.useFormat(fallback)
        }
        fallbackCheck = check
        queue.asyncAfter(deadline: .now() + .seconds(8), execute: check)
    }

    private func useFormat(_ index: Int) {
        guard let device, device.formats.indices.contains(index) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let format = device.formats[index]
            device.activeFormat = format
            if let range = format.videoSupportedFrameRateRanges.first(where: {
                $0.minFrameRate <= 60.01 && $0.maxFrameRate >= 59.9
            }) {
                let desired = CMTime(value: 1, timescale: 60)
                let duration = CMTimeMaximum(range.minFrameDuration, CMTimeMinimum(desired, range.maxFrameDuration))
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
#if os(macOS)
            systemFormatReady = false
#endif
            lastFormatKey = nil
            firstPTS = nil
            frames = 0
            measuredFPS = nil
            publish?(.reading)
        } catch {
            publish?(.failure(error.localizedDescription))
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = sample.imageBuffer, let device else { return }
        let code = CVPixelBufferGetPixelFormatType(image)
        let active = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
#if os(macOS)
        let activeSize = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        guard !require4K60 || (activeSize.width == 3840 && activeSize.height == 2160 && width == 3840 && height == 2160) else {
            if systemFormatReady {
                publish?(.failure("System capture left 4K"))
                systemFormatReady = false
            } else if lastFormatKey == nil {
                log.notice("Waiting for 4K buffers; received \(width, privacy: .public)×\(height, privacy: .public) \(pixelName(code), privacy: .public)")
                lastFormatKey = "waiting"
            }
            return
        }
        systemFormatReady = true
#endif
        let transfer = attachment(image, kCVImageBufferTransferFunctionKey)
        let primaries = attachment(image, kCVImageBufferColorPrimariesKey)
        let matrix = attachment(image, kCVImageBufferYCbCrMatrixKey)
        let key = "\(width)×\(height):\(code):\(active):\(transfer):\(primaries):\(matrix)"
        if key != lastFormatKey {
            lastFormatKey = key
            let tenBit = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(code)
            let rgb = code == active && [kCVPixelFormatType_24RGB, kCVPixelFormatType_24BGR].contains(code)
            let hdr: HDR
            if tenBit && transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
                hdr = .pq
            } else if tenBit && transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
                hdr = .hlg
            } else {
                hdr = .none
            }
            publish?(.frame(active, code, width, height, transfer, primaries, matrix, hdr, rgb, tenBit))
        }
        guard measuredFPS == nil else { return }
        let timestamp = sample.presentationTimeStamp.seconds
        guard timestamp.isFinite else { return }
        if firstPTS == nil { firstPTS = timestamp }
        frames += 1
        if let firstPTS, timestamp > firstPTS + 5 {
            measuredFPS = Double(frames - 1) / (timestamp - firstPTS)
            publish?(.rate(frames, timestamp - firstPTS))
        }
    }

    private func attachment(_ buffer: CVPixelBuffer, _ key: CFString) -> String {
        CVBufferCopyAttachment(buffer, key, nil) as? String ?? "absent"
    }
}
