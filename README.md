# CaptureRGBProbe

CaptureRGBProbe 是一个面向 Hagibis 4K（USB `048d:9335`）的 HDMI 全屏预览和原始格式验证项目。iPad 开发版通过 USBDriverKit 播放原生 XRGB24。iPad TestFlight 和 Mac 默认优先尝试系统 4K60 SDR 采集。Mac 同一个 App 也包含取得原生 XRGB24 的采集服务。各版本默认开启声音。

![CaptureRGBProbe 图标](Shared/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png)

## 已验证的硬件能力

| 平台和接口 | 模式 | 结果 |
| --- | --- | --- |
| Mac Studio，直接 USB | 1920×1080 RGB24，标称 60 fps | 475 个完整帧，59.96 fps |
| Mac Studio，直接 USB | 1920×1080 P010，标称 60 fps | 475 个完整帧，59.94 fps |
| iPad Pro 11 英寸（M4），USBDriverKit | 1920×1080 RGB24，标称 60 fps | 356 个完整帧，59.15 fps |
| Mac Studio，系统摄像头接口 | 3840×2160 NV12，标称 60 fps | 实采约 60 fps，Hagibis 音频路由至 AirPlay |
| 同一台 iPad，系统摄像头接口 | 3840×2160 NV12，标称 60 fps | 实采 60.00 fps，Hagibis 音频路由至 iPad 扬声器 |
| 同一台 iPad，系统摄像头接口 | 1920×1080 8 位 4:2:0 | 60 fps、Rec.709，Hagibis 音频路由至 iPad 扬声器 |

前三项直接 USB 实测中，USB 帧大小为 6,220,800 字节，校验拒收帧为零。产品标称的 **XRGB24** 对应本设备 UVC 格式 5 的 `MEDIASUBTYPE_RGB24`。全屏播放器使用格式 5，由 Metal 直接读取打包的 24 位颜色分量。分量进入显示时保持完整的空间分辨率。采集卡是否在内部改写 HDMI 输入的原始色度，仍需要已知 HDMI 测试图进行校验。

iPad 合并版也已完成播放实测。横屏下 Metal 成功显示原生 RGB24，按底行优先排列读取后画面方向正确。播放时 Hagibis 音频路由到 iPad 扬声器，测试片段的混音器峰值为 −34.8 dBFS。音量诊断只记录电平数值。

Mac 合并版也已在 Mac Studio 上验证。播放器正确显示 XRGB24 1080p60 档位的画面，同时读取 48 kHz、16 位 USB 双声道音频。重开 App 后画面和声音自动恢复。测试时 macOS 的媒体输出为 AirPlay，播放器混音器测得 −14.6 dBFS。

Mac 合并版的 P010 路径实测 60.03 fps，同时收到 48 kHz 双声道音频。Metal 使用 BT.2020 和 PQ 解码，测试图上的 100、200、1000 尼特通过了渲染校验，LG HDR 5K 也已确认能显示高于 SDR 白位的数值。采集卡报告的静态 UVC 色彩描述仍是 BT.709，因此播放器需要用户先确认 HDMI 源实际输出 PQ。PS5 在本次 4K60 测试中显示输出为 RGB，未显示 HDR 标记，按 PQ 预览时出现过曝。默认优先以 4K60 SDR 播放。 [USB 视频类色彩描述规范](https://cdck-file-uploads-global.s3.dualstack.us-west-2.amazonaws.com/nvidia/original/4X/7/f/f/7ff6c10d83d18060ad3fd0c816537e09314a0035.pdf#page=83)

## 构建和运行

需要 Xcode、XcodeGen，以及 Apple Silicon Mac。iPad 直采需要支持 DriverKit 的 iPad 和开发签名。

```sh
make driver-project
open DriverProbe/CaptureDriverProbe.xcodeproj
```

- **iPad** 选择 `CaptureDriverProbe` 方案。播放器与驱动在同一 App 中。首次等待画面时，App 会提示打开设置。在 App 的设置页选「驱动程序」，启用 `Hagibis UVC Probe`，必要时再拔插采集卡的 USB 线。默认格式为 XRGB24，默认请求播放采集卡声音，首次需允许麦克风权限。玩家可以切换等比或填满、调节播放音量、查看音频输出和采集诊断。App 位于前台时保持亮屏，退到后台后恢复系统自动锁屏。 [Apple 的 iPad DriverKit 启用流程](https://developer.apple.com/videos/play/wwdc2022/110373/)
- **Mac** 先安装 `libusb`（可用 `brew install libusb`），再选择 `CaptureRGBProbeMac` 方案，为 App 和 `CaptureUSBHelper` 配置同一 Apple 开发团队。构建可通过 `LIBUSB_PREFIX` 指定静态 `libusb` 的安装位置。若要在较旧的 macOS 使用，请用对应的 `MACOSX_DEPLOYMENT_TARGET` 从源码编译静态库。将签名后的 App 放在「应用程序」。默认优先使用系统 4K60，首次使用此路径时允许相机和麦克风权限。系统 4K60 不可用、启动无画面或实测帧率低于 55 fps 时优先回退到系统 1080p60；系统采集仍失败时会尝试原生 XRGB24，也可在「播放选项」里关闭「优先 4K60」手动使用 XRGB24。首次使用原生采集时点「启用采集服务」，按 macOS 提示允许后台运行。声音跟随 Mac 当前的媒体输出。 [Apple 的后台服务授权流程](https://developer.apple.com/documentation/servicemanagement/updating-your-app-package-installer-to-use-the-new-service-management-api)
- **Mac HDR10 测试** 在确认 HDMI 源实际输出 PQ 后，打开 Mac 外接显示器的高动态范围设置，并在播放器的「播放选项」中开启「HDR10（需要 PQ 输入）」。播放器切到 P010。若窗口在 SDR 屏幕上，播放器使用系统色调映射显示。SDR 源请关闭该选项。`make test-hdr` 可以在 Apple Silicon Mac 上核对 Metal 的 PQ 亮度转换。 [Apple 的 HDR 显示设置](https://support.apple.com/zh-cn/102205)
- **iPad TestFlight** 选择 `CaptureRGBProbeTestFlight` 方案，使用 iPadOS 的系统 UVC 接口。优先尝试 3840×2160、60 fps。在 M4 iPad Pro 上从 Hagibis 4K 实测收到 3840×2160 NV12，以 60.00 fps 播放。系统不提供 4K60、启动无画面或帧率低于 55 fps 时会尝试 1080p60。相同分辨率优先选择系统提供的 YUY2，可用格式也可在播放器内手动切换。首次允许相机和麦克风权限即可使用。它与 iPad 开发版使用同一 Bundle ID，安装到同一台 iPad 时会替换该开发版。
- **系统视频对照版** 用 `make apple-project` 生成独立项目，仅用于本地比较 iPadOS 相机接口的输出。已有 USBDriverKit 驱动的测试设备可先在设置中关闭驱动，再重新插拔采集卡以检查系统路径。

iPad 播放器只读映射驱动的原始帧缓冲区。Mac 播放器和采集服务通过匿名的共享缓冲区交换 RGB24 帧和 PCM 音频。播放器检查帧序号后把完整帧交给 GPU。诊断记录格式、帧数与音频电平。

两端播放器出画后，悬浮控件闲置 5 秒会收起。轻点或点击画面可重新显示控件。

Mac 播放采集画面时会保持屏幕亮起，阻止闲置触发的屏保。停止播放或关闭播放器窗口后，macOS 恢复按原有设置处理闲置。

## Mac 命令行验证

需要 `pkg-config` 和 `libusb`。

```sh
make
make test
.build/capture-rgb-probe --list
MacProbe/run-hardware-test
```

`--list` 只读描述符。实采脚本会请求管理员授权，临时接管 USB 设备并分别测试 RGB24 和 P010，每种约 8 秒。它检查协商参数、帧字节数和实际收帧率，结果写入 `.build/mac-hardware.txt`。也可在退出播放器后运行 `sudo .build/capture-rgb-probe --rgb24-audio --detach-driver`，同时计数视频帧和 PCM 音频采样。确保 HDMI 信号源有效。若 OBS 空闲，实采脚本会暂时退出 OBS，测试结束后重开。

## 图标与许可证

源码采用 [MIT 许可证](LICENSE)。图标用内置 ImageGen 生成。最终提示词如下。

> Use case: logo-brand. Design one original 1024×1024 app icon for CaptureRGBProbe, a fullscreen HDMI capture viewer and RGB signal inspection utility for iPad and Mac. Square full-bleed opaque graphite navy background, no outer app-icon rounded mask. Bold centered front-facing viewfinder silhouette with four luminous architectural corner brackets. Within it, one simple horizontal video frame composed of three parallel RGB light ribbons, individual vermilion, vivid leaf green, and electric cobalt, separated by thin dark gaps; sculpted in subtle translucent optical glass. Crisp legible silhouette at 32 px, about 15 percent quiet margin, restrained lighting and premium hardware-instrument feel. No text, no brand logos, no camera lens, no tiny UI ticks, no gradients outside the central light, no external mockup. A single icon tile, composition fills the full square background.
