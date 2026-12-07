#include "usb_audio.h"

#include <stdlib.h>

enum {
    streaming_interface = 3, streaming_alt = 1, audio_endpoint = 0x81,
    packet_bytes = 192, packets_per_transfer = 16
};

static bool audio_mode_supported(libusb_device_handle *device)
{
    struct libusb_config_descriptor *config;
    if (libusb_get_active_config_descriptor(libusb_get_device(device), &config) != 0)
        return false;

    bool found = false;
    for (unsigned i = 0; i < config->bNumInterfaces && !found; ++i) {
        const struct libusb_interface *interface = &config->interface[i];
        for (int a = 0; a < interface->num_altsetting && !found; ++a) {
            const struct libusb_interface_descriptor *alt = &interface->altsetting[a];
            if (alt->bInterfaceNumber != streaming_interface || alt->bAlternateSetting != streaming_alt ||
                alt->bInterfaceClass != LIBUSB_CLASS_AUDIO || alt->bInterfaceSubClass != 2)
                continue;

            bool format = false;
            for (int offset = 0; offset + 3 <= alt->extra_length;) {
                const uint8_t *descriptor = alt->extra + offset;
                if (descriptor[0] < 3 || descriptor[0] > alt->extra_length - offset)
                    break;
                if (descriptor[1] == 0x24 && descriptor[2] == 2 && descriptor[0] >= 11 &&
                    descriptor[3] == 1 && descriptor[4] == CaptureAudioChannels &&
                    descriptor[5] == 2 && descriptor[6] == 16 && descriptor[7] == 1) {
                    unsigned sample_rate = (unsigned)descriptor[8] | (unsigned)descriptor[9] << 8 |
                                           (unsigned)descriptor[10] << 16;
                    format = sample_rate == CaptureAudioRate;
                }
                offset += descriptor[0];
            }

            for (unsigned e = 0; e < alt->bNumEndpoints && format; ++e) {
                const struct libusb_endpoint_descriptor *endpoint = &alt->endpoint[e];
                if (endpoint->bEndpointAddress == audio_endpoint &&
                    (endpoint->bmAttributes & LIBUSB_TRANSFER_TYPE_MASK) == LIBUSB_TRANSFER_TYPE_ISOCHRONOUS &&
                    endpoint->wMaxPacketSize == packet_bytes) {
                    found = true;
                    break;
                }
            }
        }
    }
    libusb_free_config_descriptor(config);
    return found;
}

static void LIBUSB_CALL receive_audio(struct libusb_transfer *transfer)
{
    CaptureUSBAudio *audio = transfer->user_data;
    --audio->pending;
    if (audio->stopping || audio->error)
        return;

    if (transfer->status != LIBUSB_TRANSFER_COMPLETED) {
        audio->error = LIBUSB_ERROR_IO;
        return;
    }

    for (int i = 0; i < transfer->num_iso_packets; ++i) {
        const struct libusb_iso_packet_descriptor *packet = &transfer->iso_packet_desc[i];
        if (packet->status != LIBUSB_TRANSFER_COMPLETED || packet->actual_length > packet->length ||
            packet->actual_length % CaptureAudioFrameBytes != 0) {
            ++audio->rejected;
            continue;
        }
        const uint8_t *data = libusb_get_iso_packet_buffer_simple(transfer, i);
        const unsigned frames = packet->actual_length / CaptureAudioFrameBytes;
        for (unsigned byte = 0; byte + 1 < packet->actual_length; byte += 2) {
            const int16_t sample = (int16_t)(data[byte] | data[byte + 1] << 8);
            const unsigned magnitude = (unsigned)abs((int)sample);
            if (magnitude > audio->peak)
                audio->peak = magnitude;
        }
        audio->frames += frames;
        if (audio->consumer && frames)
            audio->consumer(audio->consumer_context, data, frames);
    }

    const int result = libusb_submit_transfer(transfer);
    if (result == 0)
        ++audio->pending;
    else
        audio->error = result;
}

int capture_audio_start(CaptureUSBAudio *audio, libusb_device_handle *device)
{
    if (!audio_mode_supported(device))
        return LIBUSB_ERROR_NOT_SUPPORTED;

    int result = libusb_claim_interface(device, streaming_interface);
    if (result < 0)
        return result;
    audio->claimed = true;
    result = libusb_set_interface_alt_setting(device, streaming_interface, streaming_alt);
    if (result < 0)
        return result;

    // UAC 1.0 endpoint sampling-frequency control uses a 24-bit little-endian value.
    uint8_t frequency[] = {0x80, 0xbb, 0x00};
    result = libusb_control_transfer(device, 0x22, 1, 0x0100, audio_endpoint,
                                     frequency, sizeof(frequency), 1000);
    if (result != (int)sizeof(frequency))
        return result < 0 ? result : LIBUSB_ERROR_IO;

    for (unsigned i = 0; i < sizeof(audio->transfers) / sizeof(audio->transfers[0]); ++i) {
        struct libusb_transfer *transfer = libusb_alloc_transfer(packets_per_transfer);
        uint8_t *buffer = malloc(packet_bytes * packets_per_transfer);
        if (!transfer || !buffer) {
            if (transfer)
                libusb_free_transfer(transfer);
            free(buffer);
            return LIBUSB_ERROR_NO_MEM;
        }
        audio->transfers[i] = transfer;
        libusb_fill_iso_transfer(transfer, device, audio_endpoint, buffer, packet_bytes * packets_per_transfer,
                                 packets_per_transfer, receive_audio, audio, 2000);
        libusb_set_iso_packet_lengths(transfer, packet_bytes);
        transfer->flags = LIBUSB_TRANSFER_FREE_BUFFER;
        result = libusb_submit_transfer(transfer);
        if (result < 0)
            return result;
        ++audio->pending;
    }
    return 0;
}

void capture_audio_cancel(CaptureUSBAudio *audio)
{
    audio->stopping = true;
    for (unsigned i = 0; i < sizeof(audio->transfers) / sizeof(audio->transfers[0]); ++i)
        if (audio->transfers[i])
            libusb_cancel_transfer(audio->transfers[i]);
}

void capture_audio_close(CaptureUSBAudio *audio, libusb_device_handle *device)
{
    for (unsigned i = 0; i < sizeof(audio->transfers) / sizeof(audio->transfers[0]); ++i)
        if (audio->transfers[i])
            libusb_free_transfer(audio->transfers[i]);
    if (audio->claimed) {
        libusb_set_interface_alt_setting(device, streaming_interface, 0);
        libusb_release_interface(device, streaming_interface);
    }
}
