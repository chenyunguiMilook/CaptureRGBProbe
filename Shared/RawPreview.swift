import MetalKit
import SwiftUI
#if os(macOS)
import OSLog
#endif

enum RawPreviewEvent: Equatable {
    case waiting(Int32)
    case frame
    case presented(Int)
    case failure
#if os(macOS)
    case edr(Double)
#endif
}

#if os(iOS)
struct RawPreview: UIViewRepresentable {
    var fill: Bool
    var event: (RawPreviewEvent) -> Void

    func makeCoordinator() -> RawPreviewRenderer { RawPreviewRenderer(event: event) }
    func makeUIView(context: Context) -> MTKView { context.coordinator.makeView() }
    func updateUIView(_ view: MTKView, context: Context) { context.coordinator.fill = fill }
    static func dismantleUIView(_ view: MTKView, coordinator: RawPreviewRenderer) { view.delegate = nil }
}
#elseif os(macOS)
struct RawPreview: NSViewRepresentable {
    var fill: Bool
    var hdr: Bool
    var source: RawFrameSource?
    var event: (RawPreviewEvent) -> Void

    func makeCoordinator() -> RawPreviewRenderer { RawPreviewRenderer(event: event, source: source, hdr: hdr) }
    func makeNSView(context: Context) -> MTKView { context.coordinator.makeView() }
    func updateNSView(_ view: MTKView, context: Context) { context.coordinator.fill = fill }
    static func dismantleNSView(_ view: MTKView, coordinator: RawPreviewRenderer) { view.delegate = nil }
}
#endif

typealias RawFrameSource = (UInt64, UnsafeMutableRawPointer, Int) -> UInt64

final class RawPreviewRenderer: NSObject, MTKViewDelegate {
    private let event: (RawPreviewEvent) -> Void
    private let source: RawFrameSource?
    private let hdr: Bool
    private let inFlight = DispatchSemaphore(value: 3)
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var buffers: [MTLBuffer] = []
    private var nextBuffer = 0
    private var reader: OpaquePointer?
    private var sequence: UInt64 = 0
    private var lastFrame = 0.0
    private var lastConnectionAttempt = 0.0
    private var lastWaitingError: Int32?
    private var framesSinceConnection = 0
#if os(macOS)
    private var lastEDR: Double?
#endif
    var fill = false

    init(event: @escaping (RawPreviewEvent) -> Void, source: RawFrameSource? = nil, hdr: Bool = false) {
        self.event = event
        self.source = source
        self.hdr = hdr
    }

    deinit {
        CaptureFrameReaderClose(reader)
    }

    func makeView() -> MTKView {
        let metal = MTLCreateSystemDefaultDevice()
        let view = MTKView(frame: .zero, device: metal)
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.colorPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        view.preferredFramesPerSecond = 60
        guard let metal, let library = metal.makeDefaultLibrary() else {
            notify(.failure)
            return view
        }
        if let layer = view.layer as? CAMetalLayer {
#if os(macOS)
            if hdr {
                layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
                layer.wantsExtendedDynamicRangeContent = true
                layer.edrMetadata = .hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 100)
            } else {
                layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            }
#else
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
#endif
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "captureVertex")
        descriptor.fragmentFunction = library.makeFunction(name: hdr ? "capturePQFragment" : "captureFragment")
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try? metal.makeRenderPipelineState(descriptor: descriptor)
        queue = metal.makeCommandQueue()
        buffers = (0..<3).compactMap { _ in metal.makeBuffer(length: Int(CaptureRGBFrameBytes), options: .storageModeShared) }
        if pipeline == nil || queue == nil || buffers.count != 3 {
            notify(.failure)
        } else {
            view.delegate = self
        }
        return view
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let time = CACurrentMediaTime()
#if os(macOS)
        if hdr, let screen = view.window?.screen {
            let headroom = screen.maximumExtendedDynamicRangeColorComponentValue
            if lastEDR == nil || abs(headroom - (lastEDR ?? 1)) >= 0.05 {
                lastEDR = headroom
                notify(.edr(headroom))
            }
        }
#endif
        if source == nil, reader != nil && time - lastFrame > 1.5 {
            CaptureFrameReaderClose(reader)
            reader = nil
            sequence = 0
        }
        if source == nil, reader == nil && time - lastConnectionAttempt > 0.75 {
            lastConnectionAttempt = time
            var error: Int32 = 0
            reader = CaptureFrameReaderOpen(&error)
            lastFrame = time
            framesSinceConnection = 0
            if reader == nil, error != lastWaitingError {
                lastWaitingError = error
                notify(.waiting(error))
            } else if reader != nil {
                lastWaitingError = nil
            }
        }

        guard source != nil || reader != nil, let queue, let pipeline,
              inFlight.wait(timeout: .now()) == .success else { return }
        let frame = buffers[nextBuffer]
        let copied = source?(sequence, frame.contents(), frame.length)
            ?? CaptureFrameReaderCopy(reader, sequence, frame.contents(), frame.length)
        guard copied != 0,
              let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            inFlight.signal()
            return
        }

        nextBuffer = (nextBuffer + 1) % buffers.count
        sequence = copied
        lastFrame = time
        var quad = Self.scale(drawable: view.drawableSize, fill: fill)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&quad, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        encoder.setFragmentBuffer(frame, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        command.present(drawable)
        framesSinceConnection += 1
        let frames = framesSinceConnection
#if os(macOS)
        if hdr && frames == 120 { Self.logP010Levels(frame.contents()) }
#endif
        let semaphore = inFlight
        command.addCompletedHandler { [weak self] command in
            semaphore.signal()
            guard command.status == .completed else {
                self?.notify(.failure)
                return
            }
            if frames == 1 { self?.notify(.frame) }
            if frames == 120 { self?.notify(.presented(frames)) }
        }
        command.commit()
    }

    private func notify(_ message: RawPreviewEvent) {
        DispatchQueue.main.async { [event] in event(message) }
    }

#if os(macOS)
    private static func logP010Levels(_ contents: UnsafeRawPointer) {
        let count = Int(CaptureWidth) * Int(CaptureHeight)
        let luma = contents.bindMemory(to: UInt16.self, capacity: count)
        var histogram = [Int](repeating: 0, count: 1024)
        for index in stride(from: 0, to: count, by: 73) {
            histogram[Int(luma[index] >> 6)] += 1
        }
        let samples = histogram.reduce(0, +)
        let black = histogram.firstIndex { $0 > 0 } ?? 0
        let peak = histogram.lastIndex { $0 > 0 } ?? 0
        var accumulated = 0
        let percentile = histogram.firstIndex { amount in
            accumulated += amount
            return accumulated >= (samples * 99 + 99) / 100
        } ?? peak
        Logger(subsystem: "CaptureRGBProbe", category: "video")
            .notice("P010 luma codes: minimum \(black, privacy: .public), 99th percentile \(percentile, privacy: .public), peak \(peak, privacy: .public)")
    }
#endif

    private static func scale(drawable: CGSize, fill: Bool) -> SIMD2<Float> {
        guard drawable.height > 0, drawable.width > 0 else { return SIMD2(1, 1) }
        let ratio =  Float((drawable.width / drawable.height) / (16.0 / 9.0))
        if fill {
            return ratio > 1 ? SIMD2(1, ratio) : SIMD2(1 / ratio, 1)
        }
        return ratio > 1 ? SIMD2(1 / ratio, 1) : SIMD2(1, ratio)
    }
}
