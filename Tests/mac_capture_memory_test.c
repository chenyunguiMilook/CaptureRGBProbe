#include "../Shared/MacCaptureMemory.h"

#include <assert.h>
#include <string.h>
#include <unistd.h>

int main(void)
{
    const int file = CaptureCreateCaptureFile();
    assert(file >= 0);
    assert(CaptureMapCaptureFile(file, getuid() + 1) == NULL);
    MacCaptureMemory *producer = CaptureMapCaptureFile(file, getuid());
    MacCaptureMemory *consumer = CaptureMapCaptureFile(file, getuid());
    assert(producer && consumer);
    close(file);

    uint64_t read = UINT64_MAX;
    uint32_t epoch = 0;
    float left[2] = {1, 1};
    float right[2] = {1, 1};
    CaptureReadStereo(consumer, &read, &epoch, left, right, 2);
    assert(left[0] == 0 && left[1] == 0 && right[0] == 0 && right[1] == 0);

    producer->writtenAudioFrames = CaptureStereoRingFrames - 1;
    const uint8_t samples[] = {0x00, 0x80, 0x00, 0x40, 0x00, 0x20, 0x00, 0xc0};
    CaptureWriteStereo(producer, samples, 2);
    read = CaptureStereoRingFrames - 1;
    CaptureReadStereo(consumer, &read, &epoch, left, right, 2);
    assert(left[0] == -1 && right[0] == 0.5f);
    assert(left[1] == 0.25f && right[1] == -0.5f);

    producer->sampleEpoch = 1;
    producer->writtenAudioFrames = 0;
    uint8_t initial[CaptureStereoLatencyFrames * 4] = {0};
    memcpy(initial, samples, sizeof(samples));
    CaptureWriteStereo(producer, initial, CaptureStereoLatencyFrames);
    CaptureReadStereo(consumer, &read, &epoch, left, right, 2);
    assert(epoch == 1 && read == 2 && left[0] == -1 && right[1] == -0.5f);

    CaptureUnmapCaptureFile(consumer);
    CaptureUnmapCaptureFile(producer);
    return 0;
}
