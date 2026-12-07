import AVFoundation
import SwiftUI
import UIKit

@main
struct CaptureProbeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var probe = CaptureProbe()

    var body: some Scene {
        WindowGroup {
            PlayerView(probe: probe)
                .task {
#if CAPTURE_DRIVERKIT
                    await probe.prepare(direct: true)
#else
                    await probe.prepare()
#endif
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    UIApplication.shared.isIdleTimerDisabled = phase == .active
                }
        }
    }
}

private struct PlayerView: View {
    @ObservedObject var probe: CaptureProbe
    @AppStorage("fillPreview") private var fillPreview = false
    @AppStorage("automaticHDR") private var automaticHDR = false
    @State private var controlsVisible = true
    @State private var diagnosticsVisible = false
    @State private var controlsActivity = 0
    @State private var adjustingVolume = false
#if CAPTURE_DRIVERKIT
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("didHandleDriverSetup") private var didHandleDriverSetup = false
    @State private var driverSetupVisible = false

    private var shouldGuideDriverSetup: Bool {
        probe.canGuideDriverSetup && probe.formats.isEmpty && scenePhase == .active && !didHandleDriverSetup
    }

    private func openDriverSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }
#endif

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
#if CAPTURE_DRIVERKIT
            RawPreview(fill: fillPreview, event: probe.receiveRaw)
                .ignoresSafeArea()
                .accessibilityHidden(true)
#else
            CameraPreview(session: probe.session, fill: fillPreview, hdr: automaticHDR && probe.isHDR)
                .ignoresSafeArea()
                .accessibilityHidden(true)
#endif

            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onTapGesture { controlsVisible.toggle() }
                .accessibilityLabel("HDMI preview")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { controlsVisible.toggle() }

            if probe.formats.isEmpty {
                VStack(spacing: 8) {
                    VStack(spacing: 8) {
                        Image(systemName: "cable.connector")
                            .font(.title2)
                            .accessibilityHidden(true)
                        Text(probe.videoStatus.isEmpty ? probe.deviceName : probe.videoStatus)
                            .font(.headline)
                    }
                    .allowsHitTesting(false)
#if CAPTURE_DRIVERKIT
                    if probe.canGuideDriverSetup {
                        Button("Open Settings", action: openDriverSettings)
                            .buttonStyle(.bordered)
                    }
#endif
                }
            }

            if controlsVisible || probe.formats.isEmpty {
                VStack(spacing: 12) {
                    controls
                    Spacer(minLength: 0)
                    audioControls
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .simultaneousGesture(TapGesture().onEnded { controlsActivity += 1 })
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(controlsVisible || probe.formats.isEmpty ? .automatic : .hidden)
        .autoHidePlaybackControls($controlsVisible,
                                  whenPlaying: !probe.formats.isEmpty && !adjustingVolume && !diagnosticsVisible,
                                  activity: controlsActivity)
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height }) { isWide in
            probe.noteLayout(wide: isWide)
        }
        .sheet(isPresented: $diagnosticsVisible) {
            diagnostics
        }
#if CAPTURE_DRIVERKIT
        .onChange(of: probe.formats.isEmpty, initial: true) { _, waiting in
            if !waiting { didHandleDriverSetup = true }
        }
        .task(id: shouldGuideDriverSetup) {
            guard shouldGuideDriverSetup else { return }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard shouldGuideDriverSetup else { return }
            didHandleDriverSetup = true
            driverSetupVisible = true
        }
        .alert("Enable the capture card driver", isPresented: $driverSetupVisible) {
            Button("Open Settings", action: openDriverSettings)
            Button("Later", role: .cancel) {}
        } message: {
            Text("Connect the capture card, then open Drivers in Settings and turn on Hagibis UVC Probe. Return here and reconnect the card if the picture does not appear.")
        }
#endif
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                sourceSummary
                Spacer(minLength: 12)
                playerButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                sourceSummary
                playerButtons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .accessibilityIdentifier("playerControls")
    }

    private var sourceSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(probe.formats.isEmpty ? String(localized: "HDMI preview") : probe.deviceName.trimmingCharacters(in: .whitespaces))
                .font(.headline)
            if let format = probe.selectedFormat {
                Text(probe.activeFPS.map { format.summary(fps: $0) } ?? format.dimensions)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var playerButtons: some View {
        HStack(spacing: 4) {
            if probe.formats.count > 1 {
                Menu {
                    Picker("Format", selection: Binding(
                        get: { probe.selected },
                        set: { probe.select($0) }
                    )) {
                        ForEach(probe.formats) { format in
                            Text(format.label).tag(format.id)
                        }
                    }
                } label: {
                    Label("Format", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .accessibilityIdentifier("captureFormat")
            }

            Menu {
                Picker("Picture size", selection: $fillPreview) {
                    Text("Fit").tag(false)
                    Text("Fill").tag(true)
                }
            } label: {
                Label("Picture size", systemImage: fillPreview ? "rectangle.inset.filled" : "aspectratio")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .accessibilityValue(fillPreview ? "Fill" : "Fit")
            .accessibilityIdentifier("pictureSize")

            Button {
                diagnosticsVisible = true
            } label: {
                Label("Capture diagnostics", systemImage: "info.circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("captureDiagnostics")

            Button {
                controlsVisible = false
            } label: {
                Label("Hide controls", systemImage: "arrow.up.left.and.arrow.down.right")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("hideControls")
        }
        .font(.title3)
        .buttonStyle(.plain)
    }

    private var audioControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                audioToggle
                volumeSlider.frame(width: 142)
                Text(probe.audioStatus)
                    .font(.footnote)
                    .fixedSize(horizontal: true, vertical: false)
                signalStatus
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    audioToggle
                    volumeSlider
                    signalStatus
                }
                Text(probe.audioStatus)
                    .font(.footnote)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }

    private var audioToggle: some View {
        Button {
            Task { await probe.toggleAudio() }
        } label: {
            Image(systemName: probe.audioEnabled ? "speaker.wave.2" : "speaker.slash")
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(probe.audioEnabled ? "Disable audio" : "Enable audio")
    }

    private var volumeSlider: some View {
        Slider(value: Binding(
            get: { probe.volume },
            set: { probe.setVolume($0) }
        ), in: 0...1) {
            Text("Playback volume")
        } onEditingChanged: { editing in
            adjustingVolume = editing
        }
        .accessibilityValue(probe.volume.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityIdentifier("playbackVolume")
    }

    private var signalStatus: some View {
        Text(probe.signalStatus)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var diagnostics: some View {
        NavigationStack {
            List {
                if let format = probe.selectedFormat {
                    LabeledContent("Format", value: format.label)
                }
                if !probe.videoStatus.isEmpty {
                    LabeledContent("Signal", value: probe.videoStatus)
                }
                LabeledContent("Native RGB24", value: probe.rgbStatus)
#if !CAPTURE_DRIVERKIT
                Toggle("Automatic HDR", isOn: $automaticHDR)
#endif
                LabeledContent("HDR input", value: probe.hdrStatus)
                LabeledContent("Audio", value: probe.audioStatus)
                if let url = probe.reportURL {
                    ShareLink(item: url) {
                        Label("Share diagnostics", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .navigationTitle("Capture diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { diagnosticsVisible = false }
                }
            }
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let fill: Bool
    let hdr: Bool

    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.clipsToBounds = true
        view.preview.session = session
        return view
    }

    func updateUIView(_ view: PreviewSurface, context: Context) {
        view.preview.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if #available(iOS 26, *) {
            view.preview.preferredDynamicRange = hdr ? .high : .standard
        } else {
            view.applyExtendedRange(hdr)
        }
        view.configureConnection()
    }
}

private final class PreviewSurface: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var preview: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configureConnection()
    }

    func configureConnection() {
        guard let connection = preview.connection else { return }
        if connection.isVideoMirroringSupported {
            if connection.automaticallyAdjustsVideoMirroring {
                connection.automaticallyAdjustsVideoMirroring = false
            }
            if connection.isVideoMirrored {
                connection.isVideoMirrored = false
            }
        }
        // An HDMI feed is already upright and does not rotate with the iPad.
        if connection.videoRotationAngle != 0, connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
    }

    @available(iOS, introduced: 17.0, deprecated: 26.0)
    func applyExtendedRange(_ enabled: Bool) {
        preview.wantsExtendedDynamicRangeContent = enabled
    }
}
