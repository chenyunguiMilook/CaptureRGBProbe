CC = clang
CFLAGS = -std=c17 -O2 -Wall -Wextra -Werror
USB_CFLAGS = $(shell pkg-config --cflags libusb-1.0)
USB_LIBS = $(shell pkg-config --libs libusb-1.0)

.build/capture-rgb-probe: MacProbe/probe.c MacProbe/usb_audio.c MacProbe/usb_audio.h MacProbe/mac_usb_service.h Shared/MacCaptureMemory.c Shared/MacCaptureMemory.h Shared/FrameStream.h
	mkdir -p .build
	$(CC) $(CFLAGS) $(USB_CFLAGS) MacProbe/probe.c MacProbe/usb_audio.c Shared/MacCaptureMemory.c $(USB_LIBS) -o $@

.PHONY: apple-project
apple-project:
	xcodegen generate

.PHONY: driver-project
driver-project:
	xcodegen generate --spec DriverProbe/project.yml

.build/frame-stream-test: Tests/frame_stream_test.c Shared/FrameStream.c Shared/FrameStream.h
	mkdir -p .build
	$(CC) $(CFLAGS) Tests/frame_stream_test.c Shared/FrameStream.c -o $@

.build/mac-capture-memory-test: Tests/mac_capture_memory_test.c Shared/MacCaptureMemory.c Shared/MacCaptureMemory.h Shared/FrameStream.h
	mkdir -p .build
	$(CC) $(CFLAGS) Tests/mac_capture_memory_test.c Shared/MacCaptureMemory.c -o $@

.PHONY: test
test: .build/frame-stream-test .build/mac-capture-memory-test
	.build/frame-stream-test
	.build/mac-capture-memory-test

.PHONY: test-hdr
test-hdr:
	swift Tests/mac_hdr_metal_test.swift
