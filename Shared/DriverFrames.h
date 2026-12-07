#ifndef CaptureDriverFrames_h
#define CaptureDriverFrames_h

#include "FrameStream.h"
#include <stddef.h>

typedef struct CaptureFrameReader CaptureFrameReader;

CaptureFrameReader *CaptureFrameReaderOpen(int32_t *status);
void CaptureFrameReaderClose(CaptureFrameReader *reader);
uint64_t CaptureFrameReaderCopy(CaptureFrameReader *reader, uint64_t previous,
                                void *destination, size_t capacity);

#endif
