#ifndef DriverBridge_h
#define DriverBridge_h

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint64_t stage, error, format, frame, interval, frameBytes, payloadBytes;
    uint64_t complete, rejected, elapsed, changed;
} HagibisResult;

int32_t HagibisReadProbe(HagibisResult *result, bool *found);

#endif
