import Foundation
import IOKit.pwr_mgt
import OSLog

final class PlaybackDisplaySleepAssertion {
    private var assertion: IOPMAssertionID = 0
    private let log = Logger(subsystem: "CaptureRGBProbe", category: "display-sleep")

    func setPlaybackActive(_ active: Bool) {
        guard active else {
            release()
            return
        }
        guard assertion == 0 else { return }

        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithDescription(
            "PreventUserIdleDisplaySleep" as CFString,
            "CaptureRGBProbe playback" as CFString,
            nil, nil, nil, 0, nil, &id
        )
        guard result == kIOReturnSuccess else {
            log.error("Could not keep the display awake: \(result, privacy: .public)")
            return
        }
        assertion = id
    }

    private func release() {
        guard assertion != 0 else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
    }

    deinit { release() }
}
