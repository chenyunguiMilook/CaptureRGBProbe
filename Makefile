CC = clang
CFLAGS = -std=c17 -O2 -Wall -Wextra -Werror
USB_CFLAGS = $(shell pkg-config --cflags libusb-1.0)
USB_LIBS = $(shell pkg-config --libs libusb-1.0)

.build/capture-rgb-probe: MacProbe/probe.c
	mkdir -p .build
	$(CC) $(CFLAGS) $(USB_CFLAGS) $< $(USB_LIBS) -o $@

.PHONY: apple-project
apple-project:
	xcodegen generate

.PHONY: driver-project
driver-project:
	xcodegen generate --spec DriverProbe/project.yml

.build/frame-stream-test: Tests/frame_stream_test.c Shared/FrameStream.c Shared/FrameStream.h
	mkdir -p .build
	$(CC) $(CFLAGS) Tests/frame_stream_test.c Shared/FrameStream.c -o $@

.PHONY: test
test: .build/frame-stream-test
	.build/frame-stream-test
