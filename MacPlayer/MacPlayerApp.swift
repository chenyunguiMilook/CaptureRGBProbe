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
    @AppStorage("audioEnabled") private var audioEnabled = true
    @AppStorage("fillPreview") private var fillPreview = false

    var body: some View {
        ZStack {
            Color.black
            if let region = capture.region {
                RawPreview(fill: fillPreview, source: region.copyFrame, event: videoEvent)
                    .id(capture.streaming)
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
                        Text(receiving ? "Hagibis 4K  ·  XRGB24  ·  1080p60  ·  SDR" : capture.status)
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
        .onChange(of: capture.streaming) { _, streaming in
            if !streaming { receiving = false }
        }
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                capture.refresh()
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
            log.notice("Metal rendered native 1920×1080 RGB24 from USB")
        case .presented(let frames):
            log.notice("Metal completed \(frames, privacy: .public) raw RGB24 frames")
        case .failure:
            receiving = false
            log.error("Could not render USB RGB24")
        case .waiting:
            receiving = false
        }
    }
}
