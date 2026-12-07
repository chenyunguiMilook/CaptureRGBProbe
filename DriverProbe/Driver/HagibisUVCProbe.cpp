#include "HagibisUVCProbe.h"
#include "HagibisProbeUserClient.h"
#include "ProbeResult.h"
#include "../../Shared/FrameStream.h"

#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/IOLib.h>
#include <USBDriverKit/IOUSBHostInterface.h>
#include <USBDriverKit/USBDriverKitDefs.h>
#include <os/log.h>
#include <string.h>
#include <time.h>

namespace {
constexpr uint32_t ringSize = 64;
constexpr uint32_t frameBytes = CaptureRGBFrameBytes;
constexpr uint32_t interval60 = 166666;
constexpr uint64_t runNanoseconds = 6000000000;
constexpr uint8_t rgb24GUID[] = {
    0x7d, 0xeb, 0x36, 0xe4, 0x4f, 0x52, 0xce, 0x11,
    0x9f, 0x53, 0x00, 0x20, 0xaf, 0x0b, 0xa7, 0x70
};

uint16_t read16(const uint8_t *p) {
    return static_cast<uint16_t>(p[0] | p[1] << 8);
}

uint32_t read32(const uint8_t *p) {
    return static_cast<uint32_t>(read16(p)) | static_cast<uint32_t>(read16(p + 2)) << 16;
}

bool is60(uint32_t interval) {
    return interval >= interval60 - 16 && interval <= interval60 + 19;
}

struct USBMode {
    uint8_t format = 0;
    uint8_t frame = 0;
    uint8_t endpoint = 0;
    uint32_t interval = 0;
};

USBMode findMode(const IOUSBConfigurationDescriptor *descriptor)
{
    USBMode result;
    const auto *data = reinterpret_cast<const uint8_t *>(descriptor);
    size_t remaining = read16(data + 2);
    bool videoInterface = false;
    uint8_t format = 0;

    while (remaining >= 3 && data[0] >= 3 && data[0] <= remaining) {
        const size_t length = data[0];
        if (data[1] == 4 && length >= 9) {
            videoInterface = data[2] == 1 && data[3] == 0 && data[5] == 14 && data[6] == 2;
        } else if (videoInterface && data[1] == 5 && length >= 7 &&
                   (data[2] & 0x80) && (data[3] & 3) == 2) {
            result.endpoint = data[2];
        } else if (videoInterface && data[1] == 0x24) {
            if (data[2] == 4 && length >= 22) {
                format = data[21] == 24 && memcmp(data + 5, rgb24GUID, sizeof(rgb24GUID)) == 0 ? data[3] : 0;
            } else if (data[2] == 6 || data[2] == 0x10) {
                format = 0;
            } else if (data[2] == 5 && format && length >= 26 && read16(data + 5) == 1920 &&
                       read16(data + 7) == 1080 && read32(data + 17) == frameBytes) {
                for (size_t i = 0; i < data[25] && 26 + (i + 1) * 4 <= length; ++i) {
                    const uint32_t interval = read32(data + 26 + i * 4);
                    if (!is60(interval))
                        continue;
                    result.format = format;
                    result.frame = data[3];
                    result.interval = interval;
                    break;
                }
            }
        }
        remaining -= length;
        data += length;
    }
    return result;
}

struct FrameMeter {
    uint32_t count = 0;
    uint32_t rejected = 0;
    uint32_t bytes = 0;
    int frameID = -1;
    bool invalid = false;
    bool changed = false;
    uint64_t hash = 0;
    uint64_t firstHash = 0;
    uint64_t firstTime = 0;
    uint64_t lastTime = 0;
    CaptureSharedFrames *shared = nullptr;
    uint64_t sequence = 1;
    unsigned slot = 0;

    void finish(uint64_t time) {
        if (!invalid && bytes == frameBytes) {
            if (!count) {
                firstHash = hash;
                firstTime = time;
            }
            changed |= hash != firstHash;
            lastTime = time;
            ++count;
            __atomic_store_n(&shared->sequences[slot], sequence + 1, __ATOMIC_RELEASE);
            __atomic_store_n(&shared->newestSlot, slot + 1, __ATOMIC_RELEASE);
            slot = (slot + 1) % CaptureFrameSlots;
        } else if (bytes || invalid) {
            ++rejected;
        }
        bytes = 0;
        invalid = false;
        hash = 0;
        sequence += 2;
    }

    void ingest(const uint8_t *data, uint32_t size, uint64_t time) {
        if (!size)
            return;
        if (size < 2 || data[0] < 2 || data[0] > size) {
            invalid = true;
            return;
        }

        const int nextFrame = data[1] & 1;
        if (frameID != -1 && nextFrame != frameID)
            finish(time);
        frameID = nextFrame;
        invalid |= (data[1] & 0x40) != 0;

        const uint32_t payload = size - data[0];
        if (payload > frameBytes - bytes) {
            invalid = true;
        } else if (payload && !invalid) {
            if (!bytes)
                __atomic_store_n(&shared->sequences[slot], sequence, __ATOMIC_SEQ_CST);
            memcpy(shared->frames[slot] + bytes, data + data[0], payload);
            for (uint32_t i = 0; i < payload; i += 1024)
                hash = hash * 33 + data[data[0] + i];
            bytes += payload;
        }
        if (data[1] & 2)
            finish(time);
    }
};
}

struct HagibisUVCProbe_IVars {
    IOUSBHostInterface *interface = nullptr;
    IOUSBHostPipe *pipe = nullptr;
    IOBufferMemoryDescriptor *frameMemory = nullptr;
    OSAction *completion = nullptr;
    IOBufferMemoryDescriptor *buffers[ringSize] = {};
    uint8_t *addresses[ringSize] = {};
    uint64_t values[ProbeValueCount] = {};
    USBMode mode;
    FrameMeter meter;
    uint64_t startTime = 0;
    uint32_t payload = 0;
    uint32_t nextSubmit = 0;
    uint32_t nextComplete = 0;
    uint32_t pending = 0;
    bool opened = false;
    bool reading = false;
    bool measured = false;

    kern_return_t prepareFrames() {
        constexpr size_t size = sizeof(CaptureSharedFrames);
        kern_return_t rc = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionOutIn, size, 0, &frameMemory);
        if (rc != kIOReturnSuccess)
            return rc;
        rc = frameMemory->SetLength(size);
        if (rc != kIOReturnSuccess)
            return rc;
        IOAddressSegment range{};
        rc = frameMemory->GetAddressRange(&range);
        if (rc != kIOReturnSuccess || range.length < size)
            return rc != kIOReturnSuccess ? rc : kIOReturnUnderrun;
        meter.shared = reinterpret_cast<CaptureSharedFrames *>(range.address);
        memset(meter.shared, 0, size);
        __atomic_store_n(&meter.shared->protocol, CaptureFrameProtocol, __ATOMIC_RELEASE);
        return kIOReturnSuccess;
    }

    void put(ProbeValue slot, uint64_t value) {
        __atomic_store_n(values + slot, value, __ATOMIC_RELEASE);
    }

    void publishMeter() {
        put(ProbeCompleteFrames, meter.count);
        put(ProbeRejectedFrames, meter.rejected);
        put(ProbeElapsedNanoseconds, meter.lastTime - meter.firstTime);
        put(ProbeChangedContent, meter.changed);
    }

    void fail(kern_return_t error) {
        put(ProbeError, static_cast<uint32_t>(error));
        reading = false;
        os_log(OS_LOG_DEFAULT, "Hagibis RGB24 probe error: 0x%08x", error);
    }

    kern_return_t negotiate() {
        IOBufferMemoryDescriptor *memory = nullptr;
        kern_return_t result = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionOutIn, 48, 0, &memory);
        if (result != kIOReturnSuccess)
            return result;
        result = negotiate(memory);
        memory->release();
        return result;
    }

    kern_return_t negotiate(IOBufferMemoryDescriptor *memory) {
        IOAddressSegment range{};
        kern_return_t result = memory->SetLength(48);
        if (result != kIOReturnSuccess)
            return result;
        result = memory->GetAddressRange(&range);
        if (result != kIOReturnSuccess)
            return result;
        auto *data = reinterpret_cast<uint8_t *>(range.address);
        uint16_t transferred = 0;
        result = interface->DeviceRequest(0xa1, 0x85, 0x0100, 1, 2, memory, &transferred, 1000);
        const uint16_t size = result == kIOReturnSuccess && transferred == 2 ? read16(data) : 34;
        if (size != 26 && size != 34 && size != 48)
            return kIOReturnUnsupported;

        memset(data, 0, size);
        data[0] = 1;
        data[2] = mode.format;
        data[3] = mode.frame;
        for (unsigned i = 0; i < 4; ++i)
            data[4 + i] = static_cast<uint8_t>(mode.interval >> (8 * i));

        result = interface->DeviceRequest(0x21, 1, 0x0100, 1, size, memory, &transferred, 1000);
        if (result != kIOReturnSuccess || transferred != size)
            return result != kIOReturnSuccess ? result : kIOReturnUnderrun;
        result = interface->DeviceRequest(0xa1, 0x81, 0x0100, 1, size, memory, &transferred, 1000);
        if (result != kIOReturnSuccess || transferred != size)
            return result != kIOReturnSuccess ? result : kIOReturnUnderrun;

        const uint32_t interval = read32(data + 4);
        const uint32_t bytes = read32(data + 18);
        payload = read32(data + 22);
        if (data[2] != mode.format || data[3] != mode.frame || !is60(interval) ||
            bytes != frameBytes || payload < 2 || payload > 256 * 1024)
            return kIOReturnUnsupported;
        put(ProbeFrameInterval, interval);
        put(ProbeFrameBytes, bytes);
        put(ProbePayloadBytes, payload);

        result = interface->DeviceRequest(0x21, 1, 0x0200, 1, size, memory, &transferred, 1000);
        return result == kIOReturnSuccess && transferred != size ? kIOReturnUnderrun : result;
    }

    kern_return_t prepareRing() {
        kern_return_t result = pipe->CreateMemoryDescriptorRing(ringSize);
        if (result != kIOReturnSuccess)
            return result;
        for (uint32_t i = 0; i < ringSize; ++i) {
            auto **memory = &buffers[i];
            result = IOBufferMemoryDescriptor::Create(kIOMemoryDirectionIn, payload, 0, memory);
            if (result != kIOReturnSuccess)
                return result;
            result = (*memory)->SetLength(payload);
            if (result != kIOReturnSuccess)
                return result;
            IOAddressSegment range{};
            result = (*memory)->GetAddressRange(&range);
            if (result != kIOReturnSuccess)
                return result;
            addresses[i] = reinterpret_cast<uint8_t *>(range.address);
            result = pipe->SetMemoryDescriptor(*memory, i);
            if (result != kIOReturnSuccess)
                return result;
        }
        return kIOReturnSuccess;
    }

    void refill() {
        uint32_t sizes[kIOUSBHostPipeBundlingMax];
        for (auto &size : sizes)
            size = payload;

        while (reading && ringSize - pending >= kIOUSBHostPipeBundlingMax) {
            uint32_t accepted = 0;
            const kern_return_t result = pipe->AsyncIOBundled(nextSubmit, kIOUSBHostPipeBundlingMax,
                                                              &accepted, sizes, kIOUSBHostPipeBundlingMax,
                                                              completion, 2500);
            if (result != kIOReturnSuccess || accepted == 0 || accepted > kIOUSBHostPipeBundlingMax) {
                fail(result != kIOReturnSuccess ? result : kIOReturnIOError);
                return;
            }
            pending += accepted;
            nextSubmit = (nextSubmit + accepted) % ringSize;
        }
    }
};

bool HagibisUVCProbe::init()
{
    if (!super::init())
        return false;
    ivars = IONewZero(HagibisUVCProbe_IVars, 1);
    if (!ivars)
        return false;
    ivars->meter.frameID = -1;
    ivars->meter.sequence = 1;
    return true;
}

void HagibisUVCProbe::free()
{
    if (ivars) {
        OSSafeReleaseNULL(ivars->completion);
        OSSafeReleaseNULL(ivars->pipe);
        OSSafeReleaseNULL(ivars->frameMemory);
        for (auto &buffer : ivars->buffers)
            OSSafeReleaseNULL(buffer);
        OSSafeReleaseNULL(ivars->interface);
        IOSafeDeleteNULL(ivars, HagibisUVCProbe_IVars, 1);
    }
    super::free();
}

kern_return_t IMPL(HagibisUVCProbe, Start)
{
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess)
        return result;
    auto *interface = OSDynamicCast(IOUSBHostInterface, provider);
    if (!interface)
        return kIOReturnUnsupported;
    interface->retain();
    ivars->interface = interface;
    ivars->put(ProbeStage, ProbeAttached);
    SetName("HagibisUVCProbe");
    result = RegisterService();
    if (result != kIOReturnSuccess)
        return result;

    result = interface->Open(this, 0, nullptr);
    if (result == kIOReturnSuccess) {
        ivars->opened = true;
        ivars->put(ProbeStage, ProbeOpened);
        const auto *configuration = interface->CopyConfigurationDescriptor();
        if (configuration) {
            ivars->mode = findMode(configuration);
            IOUSBHostFreeDescriptor(configuration);
        }
        if (ivars->mode.format && ivars->mode.endpoint) {
            ivars->put(ProbeFormatIndex, ivars->mode.format);
            ivars->put(ProbeFrameIndex, ivars->mode.frame);
            ivars->put(ProbeStage, ProbeFoundRGB);
            result = ivars->negotiate();
        } else {
            result = kIOReturnNotFound;
        }
    }
    if (result == kIOReturnSuccess) {
        ivars->put(ProbeStage, ProbeNegotiated);
        result = interface->CopyPipe(ivars->mode.endpoint, &ivars->pipe);
    }
    if (result == kIOReturnSuccess)
        result = ivars->prepareRing();
    if (result == kIOReturnSuccess)
        result = ivars->prepareFrames();
    if (result == kIOReturnSuccess)
        result = CreateActionReceive(0, &ivars->completion);
    if (result == kIOReturnSuccess) {
        ivars->reading = true;
        ivars->startTime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        ivars->put(ProbeStage, ProbeReading);
        ivars->refill();
    } else {
        ivars->fail(result);
        if (ivars->opened) {
            interface->Close(this, 0);
            ivars->opened = false;
        }
    }
    return kIOReturnSuccess;
}

void IMPL(HagibisUVCProbe, Receive)
{
    const uint32_t index = ioCompletionIndex;
    const uint32_t count = ioCompletionCount;
    const auto *sizes = actualByteCountArray;
    const auto *statuses = statusArray;
    const int sizeCount = actualByteCountArrayCount;
    const int statusCount = statusArrayCount;
    if (!ivars->reading)
        return;
    if (count == 0 || count > ivars->pending || index != ivars->nextComplete ||
        sizeCount < static_cast<int>(count) || statusCount < static_cast<int>(count)) {
        ivars->fail(kIOReturnIOError);
        return;
    }

    ivars->pending -= count;
    ivars->nextComplete = (ivars->nextComplete + count) % ringSize;
    const uint64_t time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (uint32_t i = 0; i < count; ++i) {
        if (statuses[i] != kIOReturnSuccess || sizes[i] > ivars->payload) {
            ivars->fail(statuses[i] != kIOReturnSuccess ? statuses[i] : kIOReturnOverrun);
            return;
        }
        ivars->meter.ingest(ivars->addresses[(index + i) % ringSize], sizes[i], time);
    }

    if (ivars->measured) {
        ivars->refill();
        return;
    }
    ivars->publishMeter();
    const auto &meter = ivars->meter;
    if (meter.firstTime && meter.lastTime - meter.firstTime >= runNanoseconds) {
        const double fps = (meter.count - 1) * 1e9 / (meter.lastTime - meter.firstTime);
        if (fps >= 59 && fps <= 61 && meter.rejected <= 4) {
            ivars->put(ProbeStage, ProbeVerified);
            ivars->measured = true;
            os_log(OS_LOG_DEFAULT, "Hagibis RGB24 verified: %u complete frames", meter.count);
        } else {
            ivars->measured = true;
            ivars->put(ProbeError, static_cast<uint32_t>(kIOReturnUnderrun));
        }
    } else if (time - ivars->startTime > runNanoseconds + 3000000000) {
        ivars->fail(kIOReturnTimeout);
    }
    ivars->refill();
}

kern_return_t IMPL(HagibisUVCProbe, Stop)
{
    ivars->reading = false;
    if (ivars->opened) {
        ivars->interface->Close(this, 0);
        ivars->opened = false;
    }
    OSSafeReleaseNULL(ivars->completion);
    ivars->put(ProbeStage, ProbeStopped);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(HagibisUVCProbe, NewUserClient)
{
    if (type != 0 || !userClient)
        return kIOReturnBadArgument;

    IOService *service = nullptr;
    const kern_return_t result = Create(this, "ProbeUserClient", &service);
    if (result != kIOReturnSuccess)
        return result;
    *userClient = OSDynamicCast(IOUserClient, service);
    if (!*userClient) {
        service->release();
        return kIOReturnUnsupported;
    }
    return kIOReturnSuccess;
}

void HagibisUVCProbe::CopyProbeResults(uint64_t *values)
{
    for (unsigned i = 0; i < ProbeValueCount; ++i)
        values[i] = __atomic_load_n(ivars->values + i, __ATOMIC_ACQUIRE);
}

kern_return_t HagibisUVCProbe::CopyFrameMemory(IOMemoryDescriptor **memory)
{
    if (!memory || !ivars->meter.shared)
        return kIOReturnNotReady;
    ivars->frameMemory->retain();
    *memory = ivars->frameMemory;
    return kIOReturnSuccess;
}
