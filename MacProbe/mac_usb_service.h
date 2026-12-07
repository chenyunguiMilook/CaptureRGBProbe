#ifndef CaptureMacUSBService_h
#define CaptureMacUSBService_h

#include "../Shared/MacCaptureMemory.h"

typedef struct CaptureUSBControl CaptureUSBControl;

CaptureUSBControl *CaptureNewUSBControl(void);
void CaptureStopUSB(CaptureUSBControl *control);
void CaptureFreeUSBControl(CaptureUSBControl *control);
void CapturePrepareUSB(MacCaptureMemory *memory);
void CaptureRunUSB(CaptureUSBControl *control, MacCaptureMemory *memory, bool include_audio, bool p010);

#endif
