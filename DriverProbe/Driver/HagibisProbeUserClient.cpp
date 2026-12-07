#include "HagibisProbeUserClient.h"
#include "HagibisUVCProbe.h"
#include "ProbeResult.h"
#include "../../Shared/FrameStream.h"

#include <DriverKit/IOLib.h>

struct HagibisProbeUserClient_IVars {
    HagibisUVCProbe *driver;
};

bool HagibisProbeUserClient::init()
{
    if (!super::init())
        return false;
    ivars = IONewZero(HagibisProbeUserClient_IVars, 1);
    return ivars != nullptr;
}

void HagibisProbeUserClient::free()
{
    if (ivars) {
        OSSafeReleaseNULL(ivars->driver);
        IOSafeDeleteNULL(ivars, HagibisProbeUserClient_IVars, 1);
    }
    super::free();
}

kern_return_t IMPL(HagibisProbeUserClient, Start)
{
    const kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess)
        return result;
    ivars->driver = OSDynamicCast(HagibisUVCProbe, provider);
    if (!ivars->driver)
        return kIOReturnUnsupported;
    ivars->driver->retain();
    return kIOReturnSuccess;
}

kern_return_t IMPL(HagibisProbeUserClient, CopyClientMemoryForType)
{
    if (type != CaptureFrameMemoryType || !options || !memory || !ivars->driver)
        return kIOReturnBadArgument;
    *options = kIOUserClientMemoryReadOnly;
    return ivars->driver->CopyFrameMemory(memory);
}

kern_return_t HagibisProbeUserClient::ExternalMethod(
    uint64_t selector, IOUserClientMethodArguments *arguments,
    const IOUserClientMethodDispatch *, OSObject *, void *)
{
    if (selector != 0 || !arguments || arguments->scalarInputCount != 0 ||
        arguments->scalarOutputCount < ProbeValueCount || !arguments->scalarOutput ||
        !ivars->driver)
        return kIOReturnBadArgument;

    ivars->driver->CopyProbeResults(arguments->scalarOutput);
    arguments->scalarOutputCount = ProbeValueCount;
    return kIOReturnSuccess;
}
