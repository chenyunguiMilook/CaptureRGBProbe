import SwiftUI
import UIKit

@main
struct DriverProbeApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DriverProbeView()
                .onChange(of: scenePhase, initial: true) { _, phase in
                    UIApplication.shared.isIdleTimerDisabled = phase == .active
                }
        }
    }
}

private struct DriverProbeView: View {
    @Environment(\.openURL) private var openURL
    @State private var status = String(localized: "Waiting for the DriverKit service")
    @State private var report = ""
    @State private var result = HagibisResult()

    var body: some View {
        NavigationStack {
            List {
                Section("Status") {
                    Text(status)
                    if result.interval > 0 {
                        LabeledContent("Negotiated resolution", value: "1920×1080")
                        LabeledContent("Complete frames", value: result.complete.formatted())
                        LabeledContent("Rejected frames", value: result.rejected.formatted())
                        if result.elapsed > 0 {
                            LabeledContent("Measured FPS", value: rate.formatted(.number.precision(.fractionLength(2))))
                        }
                    }
                }
                Section {
                    Button("Open app settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    Button("Check again") { check() }
                    if !report.isEmpty {
                        ShareLink(item: report) { Text("Share report") }
                    }
                }
            }
            .navigationTitle("Hagibis 4K USB probe")
            .task {
                while !Task.isCancelled {
                    check()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private var rate: Double {
        guard result.elapsed > 0, result.complete > 1 else { return 0 }
        return Double(result.complete - 1) * 1e9 / Double(result.elapsed)
    }

    private func check() {
        var updated = HagibisResult()
        var found = false
        let code = HagibisReadProbe(&updated, &found)
        result = updated
        status = stateLabel(found: found, code: code)
        let snapshot = """
        service_found=\(found) connection_error=\(String(UInt32(bitPattern: code), radix: 16))
        stage=\(result.stage) driver_error=\(String(result.error, radix: 16))
        format=\(result.format) frame=\(result.frame) interval_100ns=\(result.interval)
        frame_bytes=\(result.frameBytes) payload_bytes=\(result.payloadBytes)
        complete_frames=\(result.complete) rejected_frames=\(result.rejected)
        elapsed_ns=\(result.elapsed) measured_fps=\(rate) changed_content=\(result.changed)
        """
        guard report != snapshot else { return }
        report = snapshot
        let url = URL.documentsDirectory.appending(path: "driver-report.txt")
        do {
            try snapshot.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print(error.localizedDescription)
        }
    }

    private func stateLabel(found: Bool, code: Int32) -> String {
        guard found else { return String(localized: "Waiting for the DriverKit service") }
        guard code == 0 else {
            return String(localized: "Driver connection failed (\(String(UInt32(bitPattern: code), radix: 16)))")
        }
        guard result.error == 0 else {
            return String(localized: "USB test stopped (\(String(result.error, radix: 16)))")
        }
        switch result.stage {
        case 1: return String(localized: "USB interface matched")
        case 2: return String(localized: "USB interface opened")
        case 3: return String(localized: "RGB24 format found")
        case 4: return String(localized: "RGB24 negotiated")
        case 5: return String(localized: "Receiving raw RGB24")
        case 6: return String(localized: "1080p60 RGB24 verified")
        case 7: return String(localized: "USB interface disconnected")
        default: return String(localized: "Driver service detected")
        }
    }
}
