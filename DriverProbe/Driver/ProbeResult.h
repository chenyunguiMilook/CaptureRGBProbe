#ifndef ProbeResult_h
#define ProbeResult_h

enum ProbeValue {
    ProbeStage,
    ProbeError,
    ProbeFormatIndex,
    ProbeFrameIndex,
    ProbeFrameInterval,
    ProbeFrameBytes,
    ProbePayloadBytes,
    ProbeCompleteFrames,
    ProbeRejectedFrames,
    ProbeElapsedNanoseconds,
    ProbeChangedContent,
    ProbeValueCount
};

enum ProbeStep {
    ProbeAttached = 1,
    ProbeOpened,
    ProbeFoundRGB,
    ProbeNegotiated,
    ProbeReading,
    ProbeVerified,
    ProbeStopped
};

#endif
