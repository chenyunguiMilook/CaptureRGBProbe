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
    private var inputID: AudioObjectID?
    private var outputID: AudioObjectID?
    private var permission = false
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "audio")

    func configure(enabled: Bool) async {
        if !enabled {
            engine?.stop()
            engine = nil
            status = String(localized: "Audio is off")
            return
        }
        permission = await AVCaptureDevice.requestAccess(for: .audio)
        guard !Task.isCancelled else { return }
        if permission {
            updateRoute()
        } else {
            status = String(localized: "Microphone access is required")
        }
    }

    func updateRoute() {
        guard permission else { return }
        guard let input = Self.captureDevice() else {
            engine?.stop()
            engine = nil
            status = String(localized: "No USB audio input")
            return
        }
        let output = Self.deviceProperty(
            AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice
        )
        if engine?.isRunning == true, input == inputID, output == outputID { return }
        engine?.stop()
        engine = nil

        let candidate = AVAudioEngine()
        let node = candidate.inputNode
        guard let unit = node.audioUnit else {
            status = String(localized: "Could not start USB audio")
            return
        }
        var chosen = input
        let selected = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                            kAudioUnitScope_Global, 0, &chosen,
                                            UInt32(MemoryLayout<AudioObjectID>.size))
        guard selected == noErr else {
            status = String(localized: "Could not start USB audio")
            log.error("USB input selection error: \(selected, privacy: .public)")
            return
        }
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            status = String(localized: "No USB audio input")
            return
        }
        candidate.connect(node, to: candidate.mainMixerNode, format: format)
        candidate.mainMixerNode.outputVolume = Float(volume)
        do {
            try candidate.start()
            engine = candidate
            inputID = input
            outputID = output
            let actualOutput = candidate.outputNode.audioUnit.flatMap(Self.currentDevice) ?? output
            let name = actualOutput.flatMap(Self.deviceName) ?? String(localized: "System output")
            status = String(localized: "Audio output: \(name)")
            log.notice("Hagibis audio to \(name, privacy: .public), input channels \(format.channelCount)")
        } catch {
            status = String(localized: "Could not start USB audio")
            log.error("\(error.localizedDescription, privacy: .public)")
        }
    }

    private static func captureDevice() -> AudioObjectID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let read = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard read == noErr else { return nil }
        return ids.first { id in
            guard deviceName(id)?.localizedCaseInsensitiveContains("Hagibis") == true else { return false }
            var address = property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
            var size: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
        }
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
