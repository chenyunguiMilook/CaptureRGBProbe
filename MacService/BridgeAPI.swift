import Foundation

let captureServiceName = "com.chenyungui.CaptureRGBProbe.usb"
let capturePlayerIdentifier = "com.chenyungui.CaptureRGBProbe.DriverLab"

@objc(CaptureRGBUSBServiceAPI)
protocol CaptureRGBUSBServiceAPI {
    func startCapture(_ file: FileHandle, includeAudio: Bool, reply: @escaping (Int32) -> Void)
    func startP010Capture(_ file: FileHandle, reply: @escaping (Int32) -> Void)
}
