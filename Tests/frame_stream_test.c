#include "../Shared/FrameStream.h"

#include <assert.h>
#include <stdlib.h>
#include <string.h>

int main(void)
{
    CaptureSharedFrames *shared = calloc(1, sizeof(*shared));
    uint8_t *output = malloc(CaptureRGBFrameBytes);
    assert(shared && output);
    assert(CaptureCopyLatestFrame(shared, 0, output, CaptureRGBFrameBytes) == 0);

    shared->newestSlot = CaptureFrameSlots + 1;
    assert(CaptureCopyLatestFrame(shared, 0, output, CaptureRGBFrameBytes) == 0);
    shared->newestSlot = 2;
    memset(shared->frames[1], 0x9d, CaptureRGBFrameBytes);
    shared->sequences[1] = 1;
    assert(CaptureCopyLatestFrame(shared, 0, output, CaptureRGBFrameBytes) == 0);

    shared->sequences[1] = 2;
    assert(CaptureCopyLatestFrame(shared, 0, output, CaptureRGBFrameBytes - 1) == 0);
    assert(CaptureCopyLatestFrame(shared, 0, output, CaptureRGBFrameBytes) == 2);
    assert(output[0] == 0x9d && output[CaptureRGBFrameBytes - 1] == 0x9d);
    assert(CaptureCopyLatestFrame(shared, 2, output, CaptureRGBFrameBytes) == 0);

    shared->newestSlot = 1;
    shared->sequences[0] = 4;
    shared->frames[0][1920] = 0x12;
    assert(CaptureCopyLatestFrame(shared, 2, output, CaptureRGBFrameBytes) == 4);
    assert(output[0] == 0 && output[1920] == 0x12 && output[CaptureRGBFrameBytes - 1] == 0);
    free(output);
    free(shared);
    return 0;
}
