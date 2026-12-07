#include "DriverFrames.h"

#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdlib.h>

struct CaptureFrameReader {
    io_connect_t connection;
    mach_vm_address_t address;
};

CaptureFrameReader *CaptureFrameReaderOpen(int32_t *status)
{
    const io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceNameMatching("HagibisUVCProbe"));
    if (!service) {
        *status = kIOReturnNotFound;
        return NULL;
    }

    io_connect_t connection = IO_OBJECT_NULL;
    *status = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (*status != kIOReturnSuccess)
        return NULL;

    mach_vm_address_t address = 0;
    mach_vm_size_t size = 0;
    *status = IOConnectMapMemory64(connection, CaptureFrameMemoryType, mach_task_self(),
                                   &address, &size, kIOMapAnywhere | kIOMapReadOnly);
    if (*status != kIOReturnSuccess) {
        IOServiceClose(connection);
        return NULL;
    }

    CaptureSharedFrames const *shared = (const CaptureSharedFrames *)(uintptr_t)address;
    if (size < sizeof(*shared) ||
        __atomic_load_n(&shared->protocol, __ATOMIC_ACQUIRE) != CaptureFrameProtocol) {
        *status = kIOReturnUnsupported;
    } else {
        CaptureFrameReader *reader = malloc(sizeof(*reader));
        if (reader) {
            *reader = (CaptureFrameReader){.connection = connection, .address = address};
            return reader;
        }
        *status = kIOReturnNoMemory;
    }
    IOConnectUnmapMemory64(connection, CaptureFrameMemoryType, mach_task_self(), address);
    IOServiceClose(connection);
    return NULL;
}

void CaptureFrameReaderClose(CaptureFrameReader *reader)
{
    if (!reader)
        return;
    IOConnectUnmapMemory64(reader->connection, CaptureFrameMemoryType, mach_task_self(), reader->address);
    IOServiceClose(reader->connection);
    free(reader);
}

uint64_t CaptureFrameReaderCopy(CaptureFrameReader *reader, uint64_t previous,
                                void *destination, size_t capacity)
{
    return reader ? CaptureCopyLatestFrame((const CaptureSharedFrames *)(uintptr_t)reader->address,
                                          previous, destination, capacity) : 0;
}
