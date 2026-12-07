#ifndef MacCaptureMemory_h
#define MacCaptureMemory_h

#include "FrameStream.h"
#include <stdbool.h>
#include <sys/types.h>

enum {
    CaptureStereoRate = 48000,
    CaptureStereoRingFrames = 65536,
    CaptureStereoLatencyFrames = 2048
};

typedef enum CaptureServiceState {
    CaptureServiceIdle = 0,
    CaptureServiceStarting = 1,
    CaptureServiceStreaming = 2,
    CaptureServiceError = 3
} CaptureServiceState;

typedef struct {
    CaptureSharedFrames video;
    uint64_t writtenAudioFrames;
    uint32_t state;
    int32_t error;
    uint32_t audioPeak;
    uint32_t sampleEpoch;
    int16_t audio[CaptureStereoRingFrames][2];
} MacCaptureMemory;

int CaptureCreateCaptureFile(void);
MacCaptureMemory *CaptureMapCaptureFile(int fd, uid_t expectedOwner);
void CaptureUnmapCaptureFile(MacCaptureMemory *memory);
void CaptureWriteStereo(MacCaptureMemory *memory, const uint8_t *data, unsigned frames);
void CaptureReadStereo(const MacCaptureMemory *memory, uint64_t *read, uint32_t *epoch,
                       float *left, float *right, uint32_t frames);
int32_t CaptureGetServiceState(const MacCaptureMemory *memory, int32_t *error, uint32_t *peak);

#endif
