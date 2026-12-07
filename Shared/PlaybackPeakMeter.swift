import AVFoundation
import Accelerate

// A single audio tap owns this meter. It keeps only a peak and a sample count.
final class PlaybackPeakMeter: @unchecked Sendable {
    private let sampleRate: Double
    private var frames = 0
    private var peak: Float = 0
    private var reportedSilence = false
    private var reportedSignal = false

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    func measure(_ buffer: AVAudioPCMBuffer) -> Float? {
        guard !reportedSignal, let samples = buffer.floatChannelData, buffer.frameLength > 0 else {
            return nil
        }
        let channels = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        let frameCount = Int(buffer.frameLength)
        let valueCount = vDSP_Length(interleaved ? channels * frameCount : frameCount)
        for channel in 0..<(interleaved ? 1 : channels) {
            var channelPeak: Float = 0
            vDSP_maxmgv(samples[channel], 1, &channelPeak, valueCount)
            peak = max(peak, channelPeak)
        }
        frames += frameCount
        if Double(frames) >= sampleRate, peak > 0 {
            reportedSignal = true
            return peak
        }
        if Double(frames) >= sampleRate * 3, !reportedSilence {
            reportedSilence = true
            return 0
        }
        return nil
    }
}
