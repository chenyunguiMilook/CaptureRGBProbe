import Foundation
import Metal
import simd

let gpu = MTLCreateSystemDefaultDevice()!
let source = try String(contentsOfFile: "Shared/RawCapture.metal", encoding: .utf8)
let library = try gpu.makeLibrary(source: source, options: nil)
let descriptor = MTLRenderPipelineDescriptor()
descriptor.vertexFunction = library.makeFunction(name: "captureVertex")!
descriptor.fragmentFunction = library.makeFunction(name: "capturePQFragment")!
descriptor.colorAttachments[0].pixelFormat = .rgba16Float
let pipeline = try gpu.makeRenderPipelineState(descriptor: descriptor)

// Limited-range PQ at black, 100 nits, 200 nits and 1000 nits, with neutral chroma.
let width = 1920
let height = 1080
let area = width * height
let pixels = gpu.makeBuffer(length: area * 3, options: .storageModeShared)!
let samples = pixels.contents().bindMemory(to: UInt16.self, capacity: area * 3 / 2)
for row in 0..<height {
    let offset = row * width
    let levels: [UInt16] = row < height / 2 ? [64, 509] : [571, 723]
    samples.advanced(by: offset).initialize(repeating: levels[0] << 6, count: width / 2)
    samples.advanced(by: offset + width / 2).initialize(repeating: levels[1] << 6, count: width / 2)
}
samples.advanced(by: area).initialize(repeating: 512 << 6, count: area / 2)

let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                               width: 2, height: 2, mipmapped: false)
targetDescriptor.usage = .renderTarget
targetDescriptor.storageMode = .shared
let target = gpu.makeTexture(descriptor: targetDescriptor)!
let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = target
pass.colorAttachments[0].loadAction = .clear
pass.colorAttachments[0].storeAction = .store
let queue = gpu.makeCommandQueue()!
let command = queue.makeCommandBuffer()!
let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
var size = SIMD2<Float>(1, 1)
encoder.setRenderPipelineState(pipeline)
encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
encoder.setFragmentBuffer(pixels, offset: 0, index: 0)
encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
encoder.endEncoding()
command.commit()
command.waitUntilCompleted()
precondition(command.status == .completed, "Metal command did not complete")
var result = [UInt16](repeating: 0, count: 16)
result.withUnsafeMutableBytes {
    target.getBytes($0.baseAddress!, bytesPerRow: 16, from: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0)
}
let expected: [Float] = [0, 1, 2, 10]
for (pixel, value) in expected.enumerated() {
    for channel in 0..<3 {
        let linear = Float(Float16(bitPattern: result[pixel * 4 + channel]))
        precondition(abs(linear - value) < 0.05, "Pixel \(pixel) did not render at \(value * 100) nits: \(linear)")
    }
}
print("Metal rendered PQ 0, 100, 200 and 1000 nits to the expected EDR values and orientation.")
