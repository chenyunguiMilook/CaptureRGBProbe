#include "FrameStream.h"

#include <string.h>

uint64_t CaptureCopyLatestFrame(const CaptureSharedFrames *shared, uint64_t previous,
                                void *destination, size_t capacity)
{
    if (!shared || !destination || capacity < CaptureRGBFrameBytes)
        return 0;
    uint64_t slot = __atomic_load_n(&shared->newestSlot, __ATOMIC_ACQUIRE);
    if (slot == 0 || slot > CaptureFrameSlots)
        return 0;
    slot -= 1;
    const uint64_t sequence = __atomic_load_n(&shared->sequences[slot], __ATOMIC_ACQUIRE);
    if (!sequence || (sequence & 1) || sequence == previous)
        return 0;

    // A wrap during the copy invalidates this read. Never submit it to Metal.
    memcpy(destination, shared->frames[slot], CaptureRGBFrameBytes);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    return __atomic_load_n(&shared->sequences[slot], __ATOMIC_ACQUIRE) == sequence ? sequence : 0;
}
