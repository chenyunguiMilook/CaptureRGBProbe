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
        if engine?.isRunning == true, outputID == output { return }
        resetEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else { return }
        let candidate = AVAudioEngine()
        let cursor = USBPlaybackCursor(region: region)
        let source = AVAudioSourceNode(format: format) { _, _, count, buffers in
            cursor.render(count: count, buffers: buffers)
        }
        candidate.attach(source)
        let mixer = candidate.mainMixerNode
        candidate.connect(source, to: mixer, format: format)
        mixer.outputVolume = Float(volume)
        do {
            try candidate.start()
            engine = candidate
            outputID = output
            let actualOutput = candidate.outputNode.audioUnit.flatMap(Self.currentDevice) ?? output
            let name = actualOutput.flatMap(Self.deviceName) ?? String(localized: "System output")
            status = String(localized: "Audio output: \(name)")
            log.notice("Hagibis USB stereo PCM playback → \(name, privacy: .public)")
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
