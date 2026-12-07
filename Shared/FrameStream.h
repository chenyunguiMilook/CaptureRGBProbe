#ifndef CaptureFrameStream_h
#define CaptureFrameStream_h

#include <stddef.h>
#include <stdint.h>

enum {
    CaptureWidth = 1920,
    CaptureHeight = 1080,
    CaptureRGBFrameBytes = CaptureWidth * CaptureHeight * 3,
    CaptureFrameSlots = 3,
    CaptureFrameMemoryType = 0,
    CaptureFrameProtocol = 0x43525031
};

typedef struct {
    uint64_t protocol;
    uint64_t newestSlot;
    uint64_t sequences[CaptureFrameSlots];
    uint8_t frames[CaptureFrameSlots][CaptureRGBFrameBytes];
} CaptureSharedFrames;

#ifdef __cplusplus
extern "C" {
#endif

uint64_t CaptureCopyLatestFrame(const CaptureSharedFrames *shared, uint64_t previous,
                                void *destination, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
