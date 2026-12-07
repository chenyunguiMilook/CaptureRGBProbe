import AVFoundation
import AudioToolbox
import CoreAudio
import OSLog

@MainActor
final class MacCaptureAudio: ObservableObject {
    @Published var volume = 1.0 {
        didSet { engine?.mainMixerNode.outputVolume = Float(volume) }
    }
    @Published private(set) var status = String(localized: "Audio is off")
    private var engine: AVAudioEngine?
    private var systemInput: SystemAudioInput?
    private var outputID: AudioObjectID?
    private var meterInstalled = false
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "audio")

    func stop() {
        resetEngine()
        status = String(localized: "Audio is off")
    }

    func updateRoute(_ region: MacCaptureRegion) {
        let output = Self.deviceProperty(AudioObjectID(kAudioObjectSystemObject),
                                         kAudioHardwarePropertyDefaultOutputDevice)
        if engine?.isRunning == true, systemInput == nil, outputID == output { return }
        resetEngine()
        startPlayback(region, output: output)
    }

    private func startPlayback(_ region: MacCaptureRegion, output: AudioObjectID?) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else { return }
        let candidate = AVAudioEngine()
        let cursor = USBPlaybackCursor(region: region)
        let source = AVAudioSourceNode(format: format) { _, _, count, buffers in
            cursor.render(count: count, buffers: buffers)
        }
        candidate.attach(source)
        candidate.connect(source, to: candidate.mainMixerNode, format: format)
        start(candidate, output: output)
    }

    func authorizeSystemInput() async -> Bool {
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard !Task.isCancelled else { return false }
        if !allowed { status = String(localized: "Microphone access is required") }
        return allowed
    }

    func updateSystemRoute() {
        guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                                            mediaType: .audio, position: .unspecified).devices.first(where: {
            $0.localizedName.localizedCaseInsensitiveContains("Hagibis")
        }) else {
            resetEngine()
            status = String(localized: "No USB audio input")
            return
        }
        let output = Self.deviceProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        if engine?.isRunning == true, systemInput?.deviceID == device.uniqueID, outputID == output { return }
        resetEngine()
        do {
            guard let input = try SystemAudioInput(device: device) else {
                status = String(localized: "Could not start USB audio")
                return
            }
            systemInput = input
            input.start()
            startPlayback(input.region, output: output)
        } catch {
            status = String(localized: "Could not start USB audio")
            log.error("USB audio input: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func start(_ candidate: AVAudioEngine, output: AudioObjectID?) {
        let mixer = candidate.mainMixerNode
        mixer.outputVolume = Float(volume)
        do {
            try candidate.start()
            engine = candidate
            outputID = output
            let actualOutput = candidate.outputNode.audioUnit.flatMap(Self.currentDevice) ?? output
            let name = actualOutput.flatMap(Self.deviceName) ?? String(localized: "System output")
            status = String(localized: "Audio output: \(name)")
            let inputKind = systemInput == nil ? "direct USB PCM" : "system USB audio"
            log.notice("Hagibis \(inputKind, privacy: .public) → \(name, privacy: .public)")
            let outputFormat = mixer.outputFormat(forBus: 0)
            if outputFormat.sampleRate > 0, outputFormat.channelCount > 0,
               outputFormat.commonFormat == .pcmFormatFloat32 {
                let meter = PlaybackPeakMeter(sampleRate: outputFormat.sampleRate)
                mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [log] buffer, _ in
                    guard let peak = meter.measure(buffer) else { return }
                    if peak > 0 {
                        let level = 20 * log10(peak)
                        log.notice("Audio playback peak: \(level, format: .fixed(precision: 1), privacy: .public) dBFS")
                    } else {
                        log.notice("Audio playback: silence during the first three seconds")
                    }
                }
                meterInstalled = true
            }
        } catch {
            status = String(localized: "Could not start USB audio")
            log.error("\(error.localizedDescription, privacy: .public)")
        }
    }

    private func resetEngine() {
        systemInput?.stop()
        systemInput = nil
        if meterInstalled {
            engine?.mainMixerNode.removeTap(onBus: 0)
            meterInstalled = false
        }
        engine?.stop()
        engine = nil
    }

    private static func currentDevice(_ unit: AudioUnit) -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size) == noErr
            ? id : nil
    }

    private static func deviceProperty(_ owner: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = property(selector)
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(owner, &address, 0, nil, &size, &id) == noErr ? id : nil
    }

    private static func deviceName(_ owner: AudioObjectID) -> String? {
        var address = property(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(owner, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

private final class SystemAudioInput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let deviceID: String
    let region: MacCaptureRegion
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "CaptureRGBProbe.systemAudio")

    init?(device: AVCaptureDevice) throws {
        guard let region = MacCaptureRegion() else { return nil }
        self.region = region
        deviceID = device.uniqueID
        super.init()

        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { return nil }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
    }

    func start() {
        queue.async { self.session.startRunning() }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let description = sample.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate == 48_000,
              format.mChannelsPerFrame == 2, format.mBitsPerChannel == 16, format.mBytesPerFrame == 4,
              format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              format.mFormatFlags & (kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsNonInterleaved) == 0 else { return }
        try? sample.withAudioBufferList { buffers, _ in
            guard buffers.count == 1, let data = buffers[0].mData?.assumingMemoryBound(to: UInt8.self) else { return }
            CaptureWriteStereo(region.memory, data, buffers[0].mDataByteSize / 4)
        }
    }
}

// Only the audio render callback mutates this cursor.
private final class USBPlaybackCursor: @unchecked Sendable {
    private let region: MacCaptureRegion
    private var frame = UInt64.max
    private var epoch: UInt32 = 0

    init(region: MacCaptureRegion) {
        self.region = region
    }

    func render(count: AVAudioFrameCount, buffers: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let channels = UnsafeMutableAudioBufferListPointer(buffers)
        guard channels.count == 2,
              let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
              let right = channels[1].mData?.assumingMemoryBound(to: Float.self) else {
            return kAudio_ParamError
        }
        CaptureReadStereo(region.memory, &frame, &epoch, left, right, count)
        return noErr
    }
}
