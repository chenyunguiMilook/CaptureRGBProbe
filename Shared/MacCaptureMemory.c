#include "MacCaptureMemory.h"

#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

int CaptureCreateCaptureFile(void)
{
    char path[] = "/tmp/CaptureRGBProbe.XXXXXXXX";
    const int fd = mkstemp(path);
    if (fd < 0)
        return -1;
    if (unlink(path) < 0 || fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        ftruncate(fd, (off_t)sizeof(MacCaptureMemory)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

MacCaptureMemory *CaptureMapCaptureFile(int fd, uid_t expectedOwner)
{
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_nlink != 0 ||
        (info.st_mode & 0777) != 0600 || info.st_uid != expectedOwner ||
        info.st_size != (off_t)sizeof(MacCaptureMemory))
        return NULL;

    void *map = mmap(NULL, sizeof(MacCaptureMemory), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    return map == MAP_FAILED ? NULL : map;
}

void CaptureUnmapCaptureFile(MacCaptureMemory *memory)
{
    if (memory)
        munmap(memory, sizeof(*memory));
}

void CaptureWriteStereo(MacCaptureMemory *memory, const uint8_t *data, unsigned frames)
{
    const uint64_t start = __atomic_load_n(&memory->writtenAudioFrames, __ATOMIC_RELAXED);
    const unsigned mask = CaptureStereoRingFrames - 1;
    for (unsigned i = 0; i < frames; ++i) {
        const unsigned slot = (unsigned)(start + i) & mask;
        const int16_t left = (int16_t)(data[0] | data[1] << 8);
        const int16_t right = (int16_t)(data[2] | data[3] << 8);
        __atomic_store_n(&memory->audio[slot][0], left, __ATOMIC_RELAXED);
        __atomic_store_n(&memory->audio[slot][1], right, __ATOMIC_RELAXED);
        data += 4;
    }
    __atomic_store_n(&memory->writtenAudioFrames, start + frames, __ATOMIC_RELEASE);
}

void CaptureReadStereo(const MacCaptureMemory *memory, uint64_t *read, uint32_t *epoch,
                       float *left, float *right, uint32_t frames)
{
    const uint32_t current_epoch = __atomic_load_n(&memory->sampleEpoch, __ATOMIC_ACQUIRE);
    if (*epoch != current_epoch) {
        *epoch = current_epoch;
        *read = UINT64_MAX;
    }

    const uint64_t end = __atomic_load_n(&memory->writtenAudioFrames, __ATOMIC_ACQUIRE);
    if (*read == UINT64_MAX || *read > end || end - *read > CaptureStereoRate / 5) {
        *read = end >= CaptureStereoLatencyFrames ? end - CaptureStereoLatencyFrames : UINT64_MAX;
    }
    if (*read == UINT64_MAX || end - *read < frames) {
        memset(left, 0, frames * sizeof(*left));
        memset(right, 0, frames * sizeof(*right));
        *read = UINT64_MAX;
        return;
    }
    const unsigned mask = CaptureStereoRingFrames - 1;
    for (uint32_t i = 0; i < frames; ++i) {
        const unsigned slot = (unsigned)(*read + i) & mask;
        left[i] = __atomic_load_n(&memory->audio[slot][0], __ATOMIC_RELAXED) / 32768.0f;
        right[i] = __atomic_load_n(&memory->audio[slot][1], __ATOMIC_RELAXED) / 32768.0f;
    }
    *read += frames;
}

int32_t CaptureGetServiceState(const MacCaptureMemory *memory, int32_t *error, uint32_t *peak)
{
    const uint32_t state = __atomic_load_n(&memory->state, __ATOMIC_ACQUIRE);
    *error = __atomic_load_n(&memory->error, __ATOMIC_RELAXED);
    *peak = __atomic_load_n(&memory->audioPeak, __ATOMIC_RELAXED);
    return (int32_t)state;
}
