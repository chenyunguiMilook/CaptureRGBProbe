#ifndef CaptureUSBAudio_h
#define CaptureUSBAudio_h
#include <libusb.h>
#include <stdbool.h>
#include <stdint.h>

enum { CaptureAudioRate = 48000, CaptureAudioChannels = 2, CaptureAudioFrameBytes = 4 };
typedef void (*CaptureAudioConsumer)(void *context, const uint8_t *data, unsigned frames);
typedef struct {
    struct libusb_transfer *transfers[8];
    CaptureAudioConsumer consumer;
    void *consumer_context;
    unsigned pending;
    uint64_t frames;
    uint64_t rejected;
    unsigned peak;
    int error;
    bool claimed;
    bool stopping;
} CaptureUSBAudio;

int capture_audio_start(CaptureUSBAudio *audio, libusb_device_handle *device);
void capture_audio_cancel(CaptureUSBAudio *audio);
void capture_audio_close(CaptureUSBAudio *audio, libusb_device_handle *device);
#endif
