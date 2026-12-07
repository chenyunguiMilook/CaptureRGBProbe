import AppKit
import SwiftUI
import OSLog

@main
struct MacPlayerApp: App {
    var body: some Scene {
        Window("CaptureRGBProbe", id: "player") {
            MacPlayerView()
                .frame(minWidth: 480, minHeight: 270)
        }
        .defaultSize(width: 1024, height: 576)
    }
}

private struct MacPlayerView: View {
    @StateObject private var audio = MacCaptureAudio()
    @StateObject private var capture = MacUSBSession()
    @State private var receiving = false
    @State private var controls = true
    @State private var controlsActivity = 0
    @State private var adjustingVolume = false
    @State private var edr = 1.0
    @AppStorage("audioEnabled") private var audioEnabled = true
    @AppStorage("fillPreview") private var fillPreview = false
    @AppStorage("hdrEnabled") private var hdrEnabled = false

    private var videoStatus: String {
        guard receiving else { return capture.status }
        if capture.hdr {
            return edr > 1.01
                ? String(localized: "Hagibis 4K · P010 · 1080p60 · HDR10 (PQ)")
                : String(localized: "Hagibis 4K · P010 · 1080p60 · HDR10 (SDR display)")
        }
        return "Hagibis 4K · XRGB24 · 1080p60 · SDR"
    }

    var body: some View {
        ZStack {
            Color.black
            if capture.streaming, let region = capture.region {
                RawPreview(fill: fillPreview, hdr: capture.hdr, source: region.copyFrame, event: videoEvent)
                    .id(capture.hdr)
            }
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
                        Text(videoStatus)
                        Spacer()
                        if capture.needsSetup {
                            Button("Enable capture service") { capture.setup() }
                        }
                        Button {
                            NSApplication.shared.keyWindow?.toggleFullScreen(nil)
                        } label: {
                            Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                    .padding(12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    .onContinuousHover { _ in controlsActivity += 1 }
                    Spacer()
                    HStack {
                        Button { audioEnabled.toggle() } label: {
                            Image(systemName: audioEnabled ? "speaker.wave.2" : "speaker.slash")
                        }
                        .accessibilityLabel(audioEnabled ? "Disable audio" : "Enable audio")
                        Slider(value: $audio.volume, in: 0...1) {
                            Text("Playback volume")
                        } onEditingChanged: { editing in
                            adjustingVolume = editing
                        }
                        .frame(width: 128)
                        Text(audio.status)
                        Spacer()
                        Menu {
                            Toggle("HDR10 (requires PQ input)", isOn: $hdrEnabled)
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
                    .onContinuousHover { _ in controlsActivity += 1 }
                }
                .padding(14)
                .simultaneousGesture(TapGesture().onEnded { controlsActivity += 1 })
            }
        }
        .onChange(of: capture.streaming) { _, streaming in
            if !streaming {
                receiving = false
                edr = 1
            }
        }
        .preferredColorScheme(.dark)
        .autoHidePlaybackControls($controls, whenPlaying: receiving && !adjustingVolume, activity: controlsActivity)
        .task(id: hdrEnabled) {
            while !Task.isCancelled {
                capture.refresh(hdr: hdrEnabled)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task(id: audioEnabled && capture.streaming) {
            guard audioEnabled, capture.streaming, let region = capture.region else {
                audio.stop()
                return
            }
            while !Task.isCancelled {
                audio.updateRoute(region)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear {
            capture.stop()
            audio.stop()
        }
    }

    private func videoEvent(_ event: RawPreviewEvent) {
        let log = Logger(subsystem: "CaptureRGBProbe", category: "video")
        switch event {
        case .frame:
            receiving = true
            log.notice("Metal rendered native 1920×1080 \(capture.hdr ? "P010 PQ" : "RGB24", privacy: .public) from USB")
        case .presented(let frames):
            log.notice("Metal completed \(frames, privacy: .public) raw frames")
        case .failure:
            receiving = false
            log.error("Could not render USB video")
        case .waiting:
            receiving = false
        case .edr(let headroom):
            edr = headroom
            log.notice("HDR display headroom \(headroom, format: .fixed(precision: 2), privacy: .public)")
        }
    }
}
