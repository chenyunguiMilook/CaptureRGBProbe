#include <libusb.h>
#include "usb_audio.h"
#include "mac_usb_service.h"
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef CAPTURE_USB_SERVICE
#include <os/log.h>
#endif

enum {
    target_vendor = 0x048d, target_product = 0x9335,
    target_width = 1920, target_height = 1080, target_interval = 166666,
    target_frame_bytes = target_width * target_height * 3,
    transfer_count = 12, seconds = 8,
    subtype_uncompressed_format = 4, subtype_uncompressed_frame = 5,
    request_set_cur = 0x01, request_get_cur = 0x81, request_get_len = 0x85,
    selector_probe = 0x0100, selector_commit = 0x0200
};

static const uint8_t rgb24_guid[] = {
    0x7d, 0xeb, 0x36, 0xe4, 0x4f, 0x52, 0xce, 0x11,
    0x9f, 0x53, 0x00, 0x20, 0xaf, 0x0b, 0xa7, 0x70
};

static const uint8_t p010_guid[] = {
    'P', '0', '1', '0', 0x00, 0x00, 0x10, 0x00,
    0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71
};

typedef struct {
    const char *name;
    const uint8_t *guid;
    uint8_t interface, endpoint, format, frame;
    uint8_t primaries, transfer, matrix;
    uint32_t interval;
    bool has_color_descriptor;
} Mode;

struct CaptureUSBControl {
    atomic_bool stopping;
};

typedef struct {
    unsigned active_transfers;
    bool stopping;
    int usb_error;
    int frame_id;
    bool invalid_frame;
    size_t frame_bytes;
    uint64_t checksum;
    uint64_t first_checksum;
    uint64_t total_bytes;
    unsigned complete, rejected, payloads, malformed, padding_errors;
    bool varied;
    bool p010;
    double first_time, last_time;
    MacCaptureMemory *memory;
    uint64_t sequence;
    unsigned slot;
} Measurement;

static uint16_t read16(const uint8_t *data)
{
    return (uint16_t)(data[0] | (data[1] << 8));
}

static uint32_t read32(const uint8_t *data)
{
    return (uint32_t)data[0] | (uint32_t)data[1] << 8 |
           (uint32_t)data[2] << 16 | (uint32_t)data[3] << 24;
}

static void write32(uint8_t *output, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i)
        output[i] = (uint8_t)(value >> (i * 8));
}

static double now(void)
{
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return time.tv_sec + time.tv_nsec / 1e9;
}

static libusb_device *find_device(libusb_context *context)
{
    libusb_device **devices;
    ssize_t count = libusb_get_device_list(context, &devices);
    if (count < 0)
        return NULL;

    libusb_device *match = NULL;
    for (ssize_t i = 0; i < count; ++i) {
        struct libusb_device_descriptor descriptor;
        if (libusb_get_device_descriptor(devices[i], &descriptor) == 0 &&
            descriptor.idVendor == target_vendor && descriptor.idProduct == target_product) {
            if (match) {
                fputs("Multiple Hagibis 4K devices are connected. Leave only the test unit connected.\n", stderr);
                libusb_unref_device(match);
                match = NULL;
                break;
            }
            match = libusb_ref_device(devices[i]);
        }
    }
    libusb_free_device_list(devices, 1);
    return match;
}

static uint32_t frame_interval(const uint8_t *descriptor, size_t size)
{
    if (size < 26 || read16(descriptor + 5) != target_width ||
        read16(descriptor + 7) != target_height ||
        read32(descriptor + 17) != target_frame_bytes)
        return 0;

    const size_t count = descriptor[25];
    if (count == 0 && size >= 38) {
        const uint32_t minimum = read32(descriptor + 26);
        const uint32_t maximum = read32(descriptor + 30);
        const uint32_t step = read32(descriptor + 34);
        if (target_interval >= minimum && target_interval <= maximum &&
            (!step || (target_interval - minimum) % step == 0))
            return target_interval;
    }

    for (size_t i = 0; i < count && 26 + (i + 1) * 4 <= size; ++i) {
        const uint32_t interval = read32(descriptor + 26 + i * 4);
        if (interval >= 166650 && interval <= 166685)
            return interval;
    }
    return 0;
}

static void inspect_stream(const struct libusb_interface_descriptor *interface, Mode *mode)
{
    uint8_t bulk_in = 0;
    for (unsigned i = 0; i < interface->bNumEndpoints; ++i) {
        const struct libusb_endpoint_descriptor *endpoint = &interface->endpoint[i];
        if ((endpoint->bEndpointAddress & LIBUSB_ENDPOINT_DIR_MASK) == LIBUSB_ENDPOINT_IN &&
            (endpoint->bmAttributes & LIBUSB_TRANSFER_TYPE_MASK) == LIBUSB_TRANSFER_TYPE_BULK) {
            bulk_in = endpoint->bEndpointAddress;
            break;
        }
    }
    if (!bulk_in)
        return;

    uint8_t format = 0;
    const uint8_t *descriptor = interface->extra;
    size_t remaining = (size_t)interface->extra_length;
    while (remaining >= 3 && descriptor[0] >= 3 && descriptor[0] <= remaining) {
        const size_t length = descriptor[0];
        if (descriptor[1] == 0x24) {
            switch (descriptor[2]) {
            case subtype_uncompressed_format:
                format = (length >= 22 && descriptor[21] == 24 &&
                          memcmp(descriptor + 5, mode->guid, 16) == 0) ? descriptor[3] : 0;
                break;
            case 6: case 0x0a: case 0x0c: case 0x10: case 0x12:
                format = 0;
                break;
            case subtype_uncompressed_frame:
                if (format != 0 && length >= 26 && !mode->frame) {
                    const uint32_t interval = frame_interval(descriptor, length);
                    if (interval) {
                        mode->interface = interface->bInterfaceNumber;
                        mode->endpoint = bulk_in;
                        mode->format = format;
                        mode->frame = descriptor[3];
                        mode->interval = interval;
                    }
                }
                break;
            case 0x0d:
                if (length >= 6 && mode->frame && format == mode->format) {
                    mode->has_color_descriptor = true;
                    mode->primaries = descriptor[3];
                    mode->transfer = descriptor[4];
                    mode->matrix = descriptor[5];
                }
                break;
            }
        }
        descriptor += length;
        remaining -= length;
    }
}

static int inspect_device(libusb_device *device, Mode *rgb, Mode *p010)
{
    struct libusb_config_descriptor *config;
    const int result = libusb_get_active_config_descriptor(device, &config);
    if (result < 0)
        return result;

    printf("USB %04x:%04x, libusb speed code %d\n",
           target_vendor, target_product, libusb_get_device_speed(device));
    for (unsigned i = 0; i < config->bNumInterfaces; ++i) {
        const struct libusb_interface *interface = &config->interface[i];
        for (int a = 0; a < interface->num_altsetting; ++a) {
            const struct libusb_interface_descriptor *alternate = &interface->altsetting[a];
            if (alternate->bInterfaceClass == LIBUSB_CLASS_VIDEO &&
                alternate->bInterfaceSubClass == 2 && alternate->bAlternateSetting == 0) {
                inspect_stream(alternate, rgb);
                inspect_stream(alternate, p010);
            }
        }
    }
    libusb_free_config_descriptor(config);
    return 0;
}

#ifndef CAPTURE_USB_SERVICE
static void print_mode(const Mode *mode)
{
    if (!mode->frame) {
        printf("%s: no matching 1080p60 bulk mode\n", mode->name);
        return;
    }
    printf("%s: USB descriptor advertises 1920×1080 at %.3f fps, format %u, frame %u, interface %u, endpoint 0x%02x\n",
           mode->name, 1e7 / mode->interval, mode->format, mode->frame, mode->interface, mode->endpoint);
    if (mode->has_color_descriptor) {
        printf("  UVC color descriptor: primaries %u, transfer %u, matrix %u (static descriptor)\n",
               mode->primaries, mode->transfer, mode->matrix);
    }
}

#endif

static int negotiate(libusb_device_handle *device, const Mode *mode, uint32_t *payload_bytes)
{
    uint8_t control[48] = {0};
    const uint8_t read_type = (unsigned)LIBUSB_ENDPOINT_IN | (unsigned)LIBUSB_REQUEST_TYPE_CLASS | (unsigned)LIBUSB_RECIPIENT_INTERFACE;
    const uint8_t write_type = (unsigned)LIBUSB_ENDPOINT_OUT | (unsigned)LIBUSB_REQUEST_TYPE_CLASS | (unsigned)LIBUSB_RECIPIENT_INTERFACE;
    const int read_length = libusb_control_transfer(device, read_type, request_get_len,
                                                    selector_probe, mode->interface, control, 2, 1000);
    uint16_t length = read_length == 2 ? read16(control) : 34;
    if (length != 26 && length != 34 && length != 48) {
        fprintf(stderr, "Unexpected UVC probe length: %u\n", length);
        return LIBUSB_ERROR_NOT_SUPPORTED;
    }

    memset(control, 0, sizeof(control));
    control[0] = 1; /* Fix the frame interval. */
    control[2] = mode->format;
    control[3] = mode->frame;
    write32(control + 4, mode->interval);
    int result = libusb_control_transfer(device, write_type, request_set_cur,
                                         selector_probe, mode->interface, control, length, 1000);
    if (result != length) {
        fprintf(stderr, "UVC SET_CUR PROBE returned %d\n", result);
        return result < 0 ? result : LIBUSB_ERROR_IO;
    }

    result = libusb_control_transfer(device, read_type, request_get_cur,
                                     selector_probe, mode->interface, control, length, 1000);
    if (result != length) {
        fprintf(stderr, "UVC GET_CUR PROBE returned %d\n", result);
        return result < 0 ? result : LIBUSB_ERROR_IO;
    }
    const uint32_t actual_interval = read32(control + 4);
    const uint32_t actual_frame_bytes = read32(control + 18);
    *payload_bytes = read32(control + 22);
    printf("Negotiated format %u, frame %u, interval %u, frame bytes %u, payload bytes %u\n",
           control[2], control[3], actual_interval, actual_frame_bytes, *payload_bytes);
    if (control[2] != mode->format || control[3] != mode->frame ||
        actual_interval < 166650 || actual_interval > 166685 ||
        actual_frame_bytes != target_frame_bytes || *payload_bytes < 2 ||
        *payload_bytes > 8 * 1024 * 1024)
        return LIBUSB_ERROR_NOT_SUPPORTED;

    result = libusb_control_transfer(device, write_type, request_set_cur,
                                     selector_commit, mode->interface, control, length, 1000);
    if (result != length) {
        fprintf(stderr, "UVC SET_CUR COMMIT returned %d\n", result);
        return result < 0 ? result : LIBUSB_ERROR_IO;
    }
    return 0;
}

static void finish_frame(Measurement *state)
{
    if (state->invalid_frame || state->frame_bytes != target_frame_bytes) {
        if (state->frame_bytes || state->invalid_frame)
            ++state->rejected;
    } else {
        const double time = now();
        if (!state->complete) {
            state->first_time = time;
            state->first_checksum = state->checksum;
        }
        state->last_time = time;
        state->varied |= state->checksum != state->first_checksum;
        ++state->complete;
        state->total_bytes += state->frame_bytes;
        if (state->memory) {
            CaptureSharedFrames *video = &state->memory->video;
            __atomic_store_n(&video->sequences[state->slot], state->sequence + 1, __ATOMIC_RELEASE);
            __atomic_store_n(&video->newestSlot, state->slot + 1, __ATOMIC_RELEASE);
            state->slot = (state->slot + 1) % CaptureFrameSlots;
        }
    }
    state->frame_bytes = 0;
    state->invalid_frame = false;
    state->checksum = 0;
    state->sequence += 2;
}

static void payload(Measurement *state, const uint8_t *data, size_t size)
{
    if (!size)
        return;

    ++state->payloads;
    if (size < 2 || data[0] < 2 || data[0] > size) {
        ++state->malformed;
        state->invalid_frame = true;
        return;
    }

    const uint8_t flags = data[1];
    const int frame_id = flags & 1;
    if (state->frame_id != -1 && frame_id != state->frame_id)
        finish_frame(state);
    state->frame_id = frame_id;
    if (flags & 0x40)
        state->invalid_frame = true;

    const size_t bytes = size - data[0];
    if (bytes > target_frame_bytes - state->frame_bytes) {
        state->invalid_frame = true;
    } else if (bytes && !state->invalid_frame) {
        const uint8_t *video = data + data[0];
        if (state->memory) {
            CaptureSharedFrames *frames = &state->memory->video;
            if (!state->frame_bytes)
                __atomic_store_n(&frames->sequences[state->slot], state->sequence, __ATOMIC_SEQ_CST);
            memcpy(frames->frames[state->slot] + state->frame_bytes, video, bytes);
        }
        for (size_t offset = 0; offset + 1 < bytes; offset += 1024) {
            state->checksum = state->checksum * 33 + video[offset] + (video[offset + 1] << 8);
            if (state->p010 && !((state->frame_bytes + offset) & 1) && (video[offset] & 0x3f))
                ++state->padding_errors;
        }
        state->frame_bytes += bytes;
    }
    if (flags & 2)
        finish_frame(state);
}

static void LIBUSB_CALL receive(struct libusb_transfer *transfer)
{
    Measurement *state = transfer->user_data;
    --state->active_transfers;
    if (state->stopping)
        return;
    if (transfer->status != LIBUSB_TRANSFER_COMPLETED) {
        fprintf(stderr, "USB bulk transfer status: %d\n", transfer->status);
        state->usb_error = LIBUSB_ERROR_IO;
        return;
    }

    payload(state, transfer->buffer, (size_t)transfer->actual_length);
    const int result = libusb_submit_transfer(transfer);
    if (result == 0)
        ++state->active_transfers;
    else
        state->usb_error = result;
}

static void write_stereo(void *context, const uint8_t *data, unsigned frames)
{
    CaptureWriteStereo(context, data, frames);
}

static int measure(libusb_context *context, libusb_device_handle *device,
                   const Mode *mode, uint32_t payload_bytes, CaptureUSBAudio *audio,
                   CaptureUSBControl *control, MacCaptureMemory *memory)
{
    Measurement state = {.frame_id = -1, .p010 = mode->guid == p010_guid, .memory = memory};
    if (memory) {
        state.sequence = 1;
        for (unsigned i = 0; i < CaptureFrameSlots; ++i) {
            uint64_t old = __atomic_load_n(&memory->video.sequences[i], __ATOMIC_ACQUIRE);
            if (old >= state.sequence)
                state.sequence = (old | 1) + 2;
        }
    }
    struct libusb_transfer *transfers[transfer_count] = {0};
    for (unsigned i = 0; i < transfer_count; ++i) {
        struct libusb_transfer *transfer = libusb_alloc_transfer(0);
        uint8_t *buffer = malloc(payload_bytes);
        if (!transfer || !buffer) {
            if (transfer)
                libusb_free_transfer(transfer);
            free(buffer);
            state.usb_error = LIBUSB_ERROR_NO_MEM;
            break;
        }
        transfers[i] = transfer;
        libusb_fill_bulk_transfer(transfer, device, mode->endpoint, buffer,
                                  (int)payload_bytes, receive, &state, 2500);
        transfer->flags = LIBUSB_TRANSFER_FREE_BUFFER;
        const int result = libusb_submit_transfer(transfer);
        if (result < 0) {
            state.usb_error = result;
            break;
        }
        ++state.active_transfers;
    }

    const double deadline = now() + (double)seconds;
#ifdef CAPTURE_USB_SERVICE
    bool reportedRate = false;
#endif
    while (!state.usb_error && (!audio || !audio->error) &&
           (control ? !atomic_load_explicit(&control->stopping, memory_order_relaxed) : now() < deadline)) {
        struct timeval timeout = {.tv_sec = 0, .tv_usec = 250000};
        const int result = libusb_handle_events_timeout(context, &timeout);
        if (result < 0 && result != LIBUSB_ERROR_INTERRUPTED)
            state.usb_error = result;
        if (memory && state.complete && (!audio || audio->frames)) {
            __atomic_store_n(&memory->audioPeak, audio ? audio->peak : 0, __ATOMIC_RELAXED);
            __atomic_store_n(&memory->state, CaptureServiceStreaming, __ATOMIC_RELEASE);
#ifdef CAPTURE_USB_SERVICE
            const double span = state.last_time - state.first_time;
            if (!reportedRate && span >= 4) {
                reportedRate = true;
                os_log_with_type(os_log_create("CaptureRGBProbe", "usb"), OS_LOG_TYPE_DEFAULT,
                                 "Native %{public}s measured %{public}.2f fps (%{public}u frames, %{public}u rejected); USB PCM %{public}llu stereo frames",
                                 mode->name, (state.complete - 1) / span, state.complete, state.rejected,
                                 audio ? (unsigned long long)audio->frames : 0ULL);
            }
#endif
        }
    }
    state.stopping = true;
    for (unsigned i = 0; i < transfer_count; ++i) {
        if (transfers[i])
            libusb_cancel_transfer(transfers[i]);
    }
    if (audio)
        capture_audio_cancel(audio);
    while (state.active_transfers || (audio && audio->pending)) {
        struct timeval timeout = {.tv_sec = 0, .tv_usec = 250000};
        libusb_handle_events_timeout(context, &timeout);
    }
    for (unsigned i = 0; i < transfer_count; ++i) {
        if (transfers[i])
            libusb_free_transfer(transfers[i]);
    }

    if (control)
        return state.usb_error ? state.usb_error : (audio ? audio->error : 0);
    if (audio) {
        printf("USB PCM16: %llu stereo frames at 48000 Hz, rejected packets %llu, peak %u / 32768\n",
               (unsigned long long)audio->frames, (unsigned long long)audio->rejected, audio->peak);
        if (audio->error)
            return audio->error;
        if (audio->frames < CaptureAudioRate * (seconds - 2))
            return LIBUSB_ERROR_IO;
    }
    const double span = state.last_time - state.first_time;
    const double fps = span > 0 ? (state.complete - 1) / span : 0;
    printf("Complete frames: %u, rejected: %u, malformed payloads: %u, total payloads: %u\n",
           state.complete, state.rejected, state.malformed, state.payloads);
    printf("Video data: %llu bytes, measured %.2f fps, sampled content changed: %s\n",
           (unsigned long long)state.total_bytes, fps, state.varied ? "yes" : "no");
    if (state.p010) {
        printf("P010 sampled padding violations: %u. A P010 transport alone cannot verify PQ or HLG.\n",
               state.padding_errors);
    }
    if (state.usb_error)
        return state.usb_error;
    if (span < seconds - 2 || fps < 59 || fps > 61 ||
        state.rejected > state.complete / 100 + 1 || state.malformed || state.padding_errors)
        return LIBUSB_ERROR_IO;
    return 0;
}

static int capture(libusb_context *context, libusb_device *device, const Mode *mode, bool detach, bool with_audio,
                   CaptureUSBControl *control, MacCaptureMemory *memory)
{
    if (!mode->frame)
        return LIBUSB_ERROR_NOT_SUPPORTED;
    libusb_device_handle *handle;
    int result = libusb_open(device, &handle);
    if (result < 0) {
        fprintf(stderr, "Opening USB device: %s\n", libusb_error_name(result));
        return result;
    }
    if (detach) {
        result = libusb_set_auto_detach_kernel_driver(handle, 1);
        if (result < 0) {
            libusb_close(handle);
            return result;
        }
    }
    result = libusb_claim_interface(handle, mode->interface);
    if (result < 0) {
        fprintf(stderr, "Claiming video interface %u: %s\n",
                mode->interface, libusb_error_name(result));
        libusb_close(handle);
        return result;
    }

    CaptureUSBAudio audio = {0};
    if (with_audio) {
        if (memory) {
            audio.consumer = write_stereo;
            audio.consumer_context = memory;
        }
        result = capture_audio_start(&audio, handle);
        if (result < 0)
            fprintf(stderr, "Opening USB audio interface: %s\n", libusb_error_name(result));
    }
    uint32_t payload_bytes = 0;
    if (result == 0)
        result = negotiate(handle, mode, &payload_bytes);
    if (result == 0)
        result = measure(context, handle, mode, payload_bytes, with_audio ? &audio : NULL, control, memory);
    if (with_audio) {
        capture_audio_cancel(&audio);
        while (audio.pending) {
            struct timeval timeout = {.tv_sec = 0, .tv_usec = 250000};
            libusb_handle_events_timeout(context, &timeout);
        }
        capture_audio_close(&audio, handle);
    }

    const int release_result = libusb_release_interface(handle, mode->interface);
    if (release_result < 0)
        fprintf(stderr, "Releasing video interface: %s\n", libusb_error_name(release_result));
    libusb_close(handle);
    return result == 0 ? release_result : result;
}

CaptureUSBControl *CaptureNewUSBControl(void)
{
    CaptureUSBControl *control = malloc(sizeof(*control));
    if (control)
        atomic_init(&control->stopping, false);
    return control;
}

void CaptureStopUSB(CaptureUSBControl *control)
{
    atomic_store_explicit(&control->stopping, true, memory_order_relaxed);
}

void CaptureFreeUSBControl(CaptureUSBControl *control)
{
    free(control);
}

void CapturePrepareUSB(MacCaptureMemory *memory)
{
    __atomic_store_n(&memory->video.newestSlot, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&memory->video.protocol, CaptureFrameProtocol, __ATOMIC_RELEASE);
    __atomic_store_n(&memory->writtenAudioFrames, 0, __ATOMIC_RELEASE);
    __atomic_add_fetch(&memory->sampleEpoch, 1, __ATOMIC_RELEASE);
    __atomic_store_n(&memory->error, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&memory->audioPeak, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&memory->state, CaptureServiceStarting, __ATOMIC_RELEASE);
}

void CaptureRunUSB(CaptureUSBControl *control, MacCaptureMemory *memory, bool include_audio, bool use_p010)
{
    libusb_context *context;
    int result = libusb_init_context(&context, NULL, 0);
    if (result == 0) {
        libusb_device *device = find_device(context);
        if (device) {
            Mode rgb = {.name = "RGB24", .guid = rgb24_guid};
            Mode p010 = {.name = "P010", .guid = p010_guid};
            result = inspect_device(device, &rgb, &p010);
            if (result == 0)
                result = capture(context, device, use_p010 ? &p010 : &rgb, true, include_audio, control, memory);
            libusb_unref_device(device);
        } else {
            result = LIBUSB_ERROR_NO_DEVICE;
        }
        libusb_exit(context);
    }
    __atomic_store_n(&memory->error, result, __ATOMIC_RELAXED);
    __atomic_store_n(&memory->state,
                     atomic_load_explicit(&control->stopping, memory_order_relaxed) ? CaptureServiceIdle : CaptureServiceError,
                     __ATOMIC_RELEASE);
}

#ifndef CAPTURE_USB_SERVICE
int main(int argc, char **argv)
{
    const bool list = argc == 2 && strcmp(argv[1], "--list") == 0;
    const bool with_audio = argc >= 2 && strcmp(argv[1], "--rgb24-audio") == 0;
    const bool rgb_requested = with_audio || (argc >= 2 && strcmp(argv[1], "--rgb24") == 0);
    const bool p010_requested = argc >= 2 && strcmp(argv[1], "--p010") == 0;
    const bool detach = argc == 3 && strcmp(argv[2], "--detach-driver") == 0;
    if (!list && (!(rgb_requested || p010_requested) || (argc != 2 && !detach))) {
        fprintf(stderr, "Usage: %s --list | --rgb24 [--detach-driver] | --rgb24-audio [--detach-driver] | --p010 [--detach-driver]\n", argv[0]);
        return 2;
    }

    libusb_context *context;
    int result = libusb_init_context(&context, NULL, 0);
    if (result < 0) {
        fprintf(stderr, "Initializing USB: %s\n", libusb_error_name(result));
        return 1;
    }
    libusb_device *device = find_device(context);
    if (!device) {
        fputs("Hagibis 4K (048d:9335) not found or not uniquely identified.\n", stderr);
        libusb_exit(context);
        return 1;
    }
    Mode rgb = {.name = "RGB24", .guid = rgb24_guid};
    Mode p010 = {.name = "P010", .guid = p010_guid};
    result = inspect_device(device, &rgb, &p010);
    if (result == 0) {
        print_mode(&rgb);
        print_mode(&p010);
        if (!list)
            result = capture(context, device, rgb_requested ? &rgb : &p010, detach, with_audio, NULL, NULL);
    }

    libusb_unref_device(device);
    libusb_exit(context);
    if (result < 0) {
        fprintf(stderr, "Probe did not verify capture: %s\n", libusb_error_name(result));
        return 1;
    }
    if (!list)
        printf("Verified 1080p60 %s frames over USB.\n", rgb_requested ? "RGB24" : "P010");
    return 0;
}

#endif
