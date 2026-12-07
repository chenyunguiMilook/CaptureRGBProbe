#include "DriverBridge.h"
#include "../Driver/ProbeResult.h"
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>

int32_t HagibisReadProbe(HagibisResult *summary, bool *found)
{
    const io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceNameMatching("HagibisUVCProbe"));
    *found = service != IO_OBJECT_NULL;
    if (!*found)
        return kIOReturnNotFound;

    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (result != kIOReturnSuccess)
        return result;

    uint64_t values[ProbeValueCount] = {0};
    uint32_t count = ProbeValueCount;
    result = IOConnectCallScalarMethod(connection, 0, NULL, 0, values, &count);
    IOServiceClose(connection);
    if (result != kIOReturnSuccess)
        return result;
    if (count != ProbeValueCount)
        return kIOReturnUnderrun;

    *summary = (HagibisResult) {
        .stage = values[ProbeStage], .error = values[ProbeError],
        .format = values[ProbeFormatIndex], .frame = values[ProbeFrameIndex],
        .interval = values[ProbeFrameInterval], .frameBytes = values[ProbeFrameBytes],
        .payloadBytes = values[ProbePayloadBytes], .complete = values[ProbeCompleteFrames],
        .rejected = values[ProbeRejectedFrames], .elapsed = values[ProbeElapsedNanoseconds],
        .changed = values[ProbeChangedContent]
    };
    return kIOReturnSuccess;
}
