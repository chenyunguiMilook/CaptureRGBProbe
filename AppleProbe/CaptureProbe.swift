import AVFoundation
import SwiftUI

@MainActor
final class CaptureProbe: ObservableObject {
    @Published private(set) var deviceName = String(localized: "Waiting for a USB capture card")
    @Published private(set) var videoStatus = ""
    @Published private(set) var audioStatus = String(localized: "Audio is off")
    @Published private(set) var audioEnabled = false
    @Published private(set) var volume = 1.0
    @Published private(set) var activeFPS: Double?
    @Published private(set) var isHDR = false
    @Published private(set) var signalStatus = ""
    @Published private(set) var rgbStatus = String(localized: "Not measured")
    @Published private(set) var hdrStatus = String(localized: "Not measured")
    @Published private(set) var formats: [ProbeFormat] = []
    @Published private(set) var selected = 0
    @Published private(set) var reportURL: URL?
#if CAPTURE_DRIVERKIT
    @Published private(set) var canGuideDriverSetup = false
#endif

    private let video = VideoProbe()
    private let audioEngine = AVAudioEngine()
    private var observerTasks: [Task<Void, Never>] = []
    private var report: [String] = []
    private var prepared = false
    private var routedInput: String?
    private var playbackMeterInstalled = false
    private var audioGeneration = 0

    var session: AVCaptureSession { video.session }
    var selectedFormat: ProbeFormat? { formats.first { $0.id == selected } }

    func noteLayout(wide: Bool) {
        record(wide ? "Player layout: wide" : "Player layout: narrow")
    }

    func setVolume(_ value: Double) {
        volume = value
        audioEngine.mainMixerNode.outputVolume = Float(value)
    }

    func prepare(direct: Bool = false) async {
        guard !prepared else { return }
        prepared = true
        if direct {
            videoStatus = String(localized: "Waiting for XRGB24 over USBDriverKit")
        }
        video.setReceiver { [weak self] event in
            Task { @MainActor in self?.receive(event) }
        }
        for notification in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observerTasks.append(Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: notification) {
                    guard let self else { continue }
                    if !direct, AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                        video.refresh()
                    }
                    if audioEnabled { startAudio() }
                }
            })
        }
        observerTasks.append(Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                guard let self, audioEnabled else { continue }
                let input = AVAudioSession.sharedInstance().currentRoute.inputs.first
                if input?.portType != .usbAudio || input?.uid != routedInput || !audioEngine.isRunning {
                    stopAudioEngine()
                    if input?.portType == .usbAudio {
                        startAudio()
                    } else {
                        audioStatus = String(localized: "No USB audio input")
                    }
                } else {
                    reportAudioRoute()
                }
            }
        })
        if UserDefaults.standard.object(forKey: "audioEnabled") as? Bool ?? true {
            await enableAudio()
        }
#if CAPTURE_DRIVERKIT
        canGuideDriverSetup = direct
#endif
        if !direct {
            if await AVCaptureDevice.requestAccess(for: .video) {
                video.refresh()
            } else {
                videoStatus = String(localized: "Camera access is required")
            }
        }
    }

#if CAPTURE_DRIVERKIT
    func receiveRaw(_ event: RawPreviewEvent) {
        switch event {
        case .waiting(let error):
            deviceName = String(localized: "Waiting for a USB capture card")
            formats = []
            resetSignal()
            videoStatus = String(localized: "Waiting for XRGB24 over USBDriverKit")
            record("USBDriverKit reader: 0x" + String(UInt32(bitPattern: error), radix: 16))
        case .frame:
            deviceName = "Hagibis 4K"
            formats = [ProbeFormat(id: 0, width: 1920, height: 1080, code: kCVPixelFormatType_24BGR,
                                   maxFPS: 60, supports60: true)]
            videoStatus = "XRGB24 · USBDriverKit"
            signalStatus = "XRGB24 · SDR"
            rgbStatus = String(localized: "Detected")
            hdrStatus = String(localized: "SDR input")
            record("Metal rendered native 1920×1080 RGB24 from USBDriverKit")
        case .presented(let frames):
            record("Metal completed \(frames) native RGB24 frames")
        case .failure:
            videoStatus = String(localized: "Could not render XRGB24")
            record("Metal could not render USBDriverKit RGB24")
        }
    }
#endif

    func select(_ id: Int) {
        selected = id
        video.select(id)
    }

    func toggleAudio() async {
        if audioEnabled {
            UserDefaults.standard.set(false, forKey: "audioEnabled")
            audioEnabled = false
            stopAudioEngine()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioStatus = String(localized: "Audio is off")
            return
        }
        UserDefaults.standard.set(true, forKey: "audioEnabled")
        await enableAudio()
    }

    private func enableAudio() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            audioStatus = String(localized: "Microphone access is required")
            return
        }
        audioEnabled = true
        startAudio()
    }

    private func startAudio() {
        let session = AVAudioSession.sharedInstance()
        stopAudioEngine()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
            guard let usb = session.availableInputs?.first(where: {
                $0.portType == .usbAudio && $0.portName.localizedCaseInsensitiveContains("Hagibis")
            }) else {
                audioStatus = String(localized: "No USB audio input")
                record("No Hagibis USB audio input")
                return
            }
            try session.setPreferredInput(usb)
            guard session.currentRoute.inputs.contains(where: { $0.uid == usb.uid }) else {
                audioStatus = String(localized: "No USB audio input")
                return
            }

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                audioStatus = String(localized: "No USB audio input")
                return
            }
            audioEngine.connect(input, to: audioEngine.mainMixerNode, format: format)
            audioEngine.mainMixerNode.outputVolume = Float(volume)
            routedInput = usb.uid
            try audioEngine.start()
            installPlaybackMeter()
            reportAudioRoute()
        } catch {
            stopAudioEngine()
            audioStatus = String(localized: "Could not start USB audio")
            record("USB audio error: \(error)")
        }
    }

    private func installPlaybackMeter() {
        let mixer = audioEngine.mainMixerNode
        let format = mixer.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            return
        }
        let generation = audioGeneration
        let meter = PlaybackPeakMeter(sampleRate: format.sampleRate)
        mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let measurement = meter.measure(buffer) else { return }
            Task { @MainActor in
                guard let self, self.audioGeneration == generation else { return }
                if measurement > 0 {
                    self.record(String(format: "Audio playback peak (after app volume): %.1f dBFS", 20 * log10(measurement)))
                } else {
                    self.record("Audio playback: silence during the first three seconds")
                }
            }
        }
        playbackMeterInstalled = true
    }

    private func stopAudioEngine() {
        audioGeneration += 1
        if playbackMeterInstalled {
            audioEngine.mainMixerNode.removeTap(onBus: 0)
            playbackMeterInstalled = false
        }
        audioEngine.stop()
        if routedInput != nil {
            audioEngine.disconnectNodeOutput(audioEngine.inputNode)
        }
        routedInput = nil
    }

    private func reportAudioRoute() {
        let route = AVAudioSession.sharedInstance().currentRoute
        let output = route.outputs.map(\.portName).joined(separator: ", ")
        audioStatus = String(localized: "Audio output: \(output.isEmpty ? String(localized: "System output") : output)")
        record("Audio route: \(route.inputs.map(\.portName)) → \(route.outputs.map(\.portName))")
    }

    private func receive(_ event: VideoProbe.Event) {
        switch event {
        case .absent:
            deviceName = String(localized: "Waiting for a USB capture card")
            formats = []
            resetSignal()
            videoStatus = ""
            record("No external capture card")
        case let .device(name, modes, preferred):
            deviceName = name
            formats = modes
            selected = preferred
            record("Device: \(name)")
            for mode in modes {
                record("Mode \(mode.id): \(mode.label), 60 fps: \(mode.supports60)")
            }
        case .reading:
            resetSignal()
            videoStatus = String(localized: "Reading the native pixel format…")
        case .fallback(let index):
            selected = index
            record("4K60 preview fell back to 1080p60")
        case let .frame(active, buffer, width, height, transfer, primaries, matrix, hdr, rgb, tenBit):
            isHDR = hdr != .none
            rgbStatus = rgb ? String(localized: "Detected") : String(localized: "Unavailable in current mode")
            hdrStatus = isHDR ? String(localized: "Detected") : String(localized: "Unavailable in current mode")
            let label: String
            if rgb {
                label = String(localized: "Native RGB24")
            } else if hdr == .pq {
                label = String(localized: "HDR · 10-bit PQ")
            } else if hdr == .hlg {
                label = String(localized: "HDR · 10-bit HLG")
            } else if tenBit {
                label = String(localized: "10-bit · HDR unverified")
            } else if buffer == kCVPixelFormatType_422YpCbCr8_yuvs {
                label = "YUY2 · 4:2:2"
            } else if buffer == kCVPixelFormatType_422YpCbCr8 {
                label = "UYVY · 4:2:2"
            } else if transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String),
                      [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarFullRange].contains(buffer) {
                label = String(localized: "8-bit 4:2:0 · Rec.709")
            } else {
                label = String(localized: "HDR unverified")
            }
            signalStatus = label
            videoStatus = "\(label) (\(pixelName(buffer)))"
            record("Native frame: \(width)×\(height) active=\(pixelName(active)) buffer=\(pixelName(buffer)) transfer=\(transfer) primaries=\(primaries) matrix=\(matrix)")
        case let .rate(frames, duration):
            let fps = Double(frames - 1) / duration
            activeFPS = fps
            record(String(format: "Frame-rate sample: %d buffers in %.3f seconds (%.2f fps)", frames, duration, fps))
        case let .failure(error):
            resetSignal()
            videoStatus = String(localized: "Could not start video capture")
            record("Video error: \(error)")
        }
    }

    private func resetSignal() {
        activeFPS = nil
        isHDR = false
        signalStatus = ""
        rgbStatus = String(localized: "Not measured")
        hdrStatus = String(localized: "Not measured")
    }

    private func record(_ line: String) {
        guard report.last != line else { return }
        report.append(line)
        print(line)
        let url = URL.documentsDirectory.appending(path: "probe.txt")
        do {
            try report.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
            reportURL = url
        } catch {
            print("Could not write probe.txt: \(error)")
        }
    }
}
