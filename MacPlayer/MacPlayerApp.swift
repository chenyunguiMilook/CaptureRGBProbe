import AppKit
import SwiftUI
import OSLog
import SystemExtensions

@main
struct MacPlayerApp: App {
    var body: some Scene {
        WindowGroup {
            MacPlayerView()
                .frame(minWidth: 480, minHeight: 270)
        }
        .defaultSize(width: 1024, height: 576)
    }
}

private struct MacPlayerView: View {
    @StateObject private var audio = MacCaptureAudio()
    @StateObject private var activation = MacDriverActivation()
    @State private var receiving = false
    @State private var controls = true
    @State private var videoStatus = String(localized: "Waiting for XRGB24 over USBDriverKit")
    @AppStorage("audioEnabled") private var audioEnabled = true
    @AppStorage("fillPreview") private var fillPreview = false

    var body: some View {
        ZStack {
            Color.black
            RawPreview(fill: fillPreview, event: videoEvent)
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onTapGesture { controls.toggle() }
                .accessibilityLabel(controls ? "Hide controls" : "Show controls")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { controls.toggle() }
            if controls || !receiving {
                VStack {
                    HStack {
                        Text(receiving ? "Hagibis 4K  ·  XRGB24  ·  1080p60  ·  SDR" : videoStatus)
                        Spacer()
                        if !receiving {
                            Button("Enable driver") { activation.activate() }
                        }
                        Button {
                            NSApplication.shared.keyWindow?.toggleFullScreen(nil)
                        } label: {
                            Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                    .padding(12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    if let status = activation.status, !receiving {
                        Text(status).font(.callout).padding(8)
                            .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    }
                    Spacer()
                    HStack {
                        Button { audioEnabled.toggle() } label: {
                            Image(systemName: audioEnabled ? "speaker.wave.2" : "speaker.slash")
                        }
                        .accessibilityLabel(audioEnabled ? "Disable audio" : "Enable audio")
                        Slider(value: $audio.volume, in: 0...1) { Text("Playback volume") }
                            .frame(width: 128)
                        Text(audio.status)
                        Spacer()
                        Menu {
                            Picker("Picture size", selection: $fillPreview) {
                                Text("Fit").tag(false)
                                Text("Fill").tag(true)
                            }
                        } label: {
                            Label("Playback options", systemImage: "slider.horizontal.3")
                        }
                    }
                    .padding(12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
                .padding(14)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: audioEnabled) {
            await audio.configure(enabled: audioEnabled)
            guard audioEnabled else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { audio.updateRoute() }
            }
        }
    }

    private func videoEvent(_ event: RawPreviewEvent) {
        let log = Logger(subsystem: "CaptureRGBProbe", category: "video")
        switch event {
        case .frame:
            receiving = true
            log.notice("Metal rendered native 1920×1080 RGB24 from USBDriverKit")
        case .presented(let frames):
            log.notice("Metal completed \(frames, privacy: .public) raw RGB24 frames")
        case .waiting(let error):
            receiving = false
            videoStatus = String(localized: "Waiting for XRGB24 over USBDriverKit")
            log.notice("USBDriverKit reader status: \(error, privacy: .public)")
        case .failure:
            receiving = false
            videoStatus = String(localized: "Could not render XRGB24")
            log.error("Could not render USBDriverKit RGB24")
        }
    }
}

final class MacDriverActivation: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published private(set) var status: String?

    func activate() {
        status = String(localized: "Requesting driver activation…")
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: "com.chenyungui.CaptureRGBProbe.DriverLab.HagibisUVC", queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status = String(localized: "Approve the Hagibis driver in System Settings.")
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        status = result == .willCompleteAfterReboot
            ? String(localized: "Driver activation will finish after restarting the Mac.")
            : String(localized: "Driver enabled. Reconnect the USB cable if needed.")
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let failure = error as NSError
        status = String(localized: "Driver activation failed (\(failure.domain) \(failure.code)).")
        Logger(subsystem: "CaptureRGBProbe", category: "driver").error("\(failure, privacy: .public)")
    }
}
