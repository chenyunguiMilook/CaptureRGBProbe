# CaptureRGBProbe

CaptureRGBProbe 是一个面向 Hagibis 4K（USB `048d:9335`）的 HDMI 全屏预览和原始格式验证项目。iPad 播放器包含 USBDriverKit 驱动，使用独立 USB 音频输入播放声音。Mac 播放器采用同一套取帧协议，另有可单独运行的 USB 命令行验证工具。

![CaptureRGBProbe 图标](Shared/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png)

## 已验证的硬件能力

| 平台和接口 | 模式 | 结果 |
| --- | --- | --- |
| Mac Studio，直接 USB | 1920×1080 RGB24，标称 60 fps | 475 个完整帧，59.96 fps |
| Mac Studio，直接 USB | 1920×1080 P010，标称 60 fps | 475 个完整帧，59.94 fps |
| iPad Pro 11 英寸（M4），USBDriverKit | 1920×1080 RGB24，标称 60 fps | 356 个完整帧，59.15 fps |
| 同一台 iPad，系统摄像头接口 | 1920×1080 8 位 4:2:0 | 60 fps、Rec.709，Hagibis 音频路由至 iPad 扬声器 |

前三项直接 USB 实测中，USB 帧大小为 6,220,800 字节，校验拒收帧为零。产品标称的 **XRGB24** 对应本设备 UVC 格式 5 的 `MEDIASUBTYPE_RGB24`。全屏播放器使用格式 5，由 Metal 直接读取打包的 24 位颜色分量。分量进入显示时保持完整的空间分辨率。采集卡是否在内部改写 HDMI 输入的原始色度，仍需要已知 HDMI 测试图进行校验。

iPad 合并版也已完成播放实测。横屏下 Metal 成功显示原生 RGB24，按底行优先排列读取后画面方向正确。播放时 Hagibis 音频路由到 iPad 扬声器，测试片段的混音器峰值为 −34.8 dBFS。音量诊断只记录电平数值。

P010 实采证明 Mac 可收到 10 位数据。采集卡的静态 UVC 色彩描述给出 BT.709，现有测试没有确认 PQ 或 HLG。默认的 XRGB24 播放路径按 SDR 显示。用已知 HDR 源验证输入、传递函数和显示，才是 HDR 的验收条件。 [USB 视频类色彩描述规范](https://cdck-file-uploads-global.s3.dualstack.us-west-2.amazonaws.com/nvidia/original/4X/7/f/f/7ff6c10d83d18060ad3fd0c816537e09314a0035.pdf#page=83)

## 构建和运行

需要 Xcode、XcodeGen，以及 Apple Silicon Mac。iPad 直采需要支持 DriverKit 的 iPad 和开发签名。

```sh
make driver-project
open DriverProbe/CaptureDriverProbe.xcodeproj
```

- **iPad** 选择 `CaptureDriverProbe` 方案。播放器与驱动在同一 App 中。在 iPad 系统设置的 App 页面启用 `Hagibis UVC Probe`，再拔插采集卡的 USB 线。默认格式为 XRGB24，默认请求播放采集卡声音，首次需允许麦克风权限。玩家可以切换等比或填满、调节播放音量、查看音频输出和采集诊断。App 位于前台时保持亮屏，退到后台后恢复系统自动锁屏。 [Apple 的 iPad DriverKit 启用流程](https://developer.apple.com/videos/play/wwdc2022/110373/)
- **Mac** 选择 `CaptureRGBProbeMac` 方案。Mac GUI 已通过无签名编译，真机签名需要团队获得 `com.apple.developer.driverkit.userclient-access`。签名后将 App 放在「应用程序」，打开 App 并启用驱动，然后在系统设置允许该扩展。当前开发团队尚缺该签名权限，因此 Mac GUI 的直采和声音联动还未实测。 [Apple 的 DriverKit 签名权限](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development)
- **系统视频对照版** 用 `make apple-project` 生成独立项目，仅用于比较 iPadOS 内建相机接口的输出。正常使用合并版只需要一个 App。如需切回系统 UVC 路径，先关闭实验驱动并重新插拔采集卡。

播放器的原始帧缓冲区由驱动只读映射给 App。App 检查帧序号后再把完整帧交给 GPU。测试和播放器诊断只保存计数与格式信息。

## Mac 命令行验证

需要 `pkg-config` 和 `libusb`。

```sh
make
make test
.build/capture-rgb-probe --list
MacProbe/run-hardware-test
```

`--list` 只读描述符。实采脚本会请求管理员授权，临时接管 USB 设备并分别测试 RGB24 和 P010，每种约 8 秒。它检查协商参数、帧字节数和实际收帧率，结果写入 `.build/mac-hardware.txt`。确保 HDMI 信号源有效。若 OBS 空闲，脚本会暂时退出 OBS，测试结束后重开。

## 图标与许可证

源码采用 [MIT 许可证](LICENSE)。图标用内置 ImageGen 生成。最终提示词如下。

> Use case: logo-brand. Design one original 1024×1024 app icon for CaptureRGBProbe, a fullscreen HDMI capture viewer and RGB signal inspection utility for iPad and Mac. Square full-bleed opaque graphite navy background, no outer app-icon rounded mask. Bold centered front-facing viewfinder silhouette with four luminous architectural corner brackets. Within it, one simple horizontal video frame composed of three parallel RGB light ribbons, individual vermilion, vivid leaf green, and electric cobalt, separated by thin dark gaps; sculpted in subtle translucent optical glass. Crisp legible silhouette at 32 px, about 15 percent quiet margin, restrained lighting and premium hardware-instrument feel. No text, no brand logos, no camera lens, no tiny UI ticks, no gradients outside the central light, no external mockup. A single icon tile, composition fills the full square background.
