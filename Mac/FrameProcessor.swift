import Foundation
import Metal
import MetalPerformanceShaders
import CoreVideo

struct GPUColorTarget { var h, s, v, hueTol, satTol, valTol, enabled, pad: Float }
struct GPUParams { var c0, c1, c2: GPUColorTarget }
struct GPUROI {
    var ax, ay, bx, by, halfWidth: Float
    var useROI: UInt32
    // Círculo opcional para restringir a segunda cor (não usado no momento).
    var cx: Float = 0, cy: Float = 0, cr: Float = 0, crIn: Float = 0
    var useCircle: UInt32 = 0
}

/// Resultado da segmentação de um frame.
struct FrameMeasurement {
    var seq: UInt64
    var ptsNanos: Int64
    var width: Int
    var height: Int
    var greenCount: Int
    var green: CGPoint
    var blueCount: Int
    var blue: CGPoint
    /// Cópia das máscaras (RGBA8: R verde, G azul, B amarelo), só em alguns frames.
    var mask: Data?
}

/// Segmentação de cor na GPU: HSV → 3 máscaras → abertura morfológica 3×3 → momentos.
/// Acompanha 240 fps com folga em Macs com Apple Silicon.
final class FrameProcessor {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let classifyPipeline: MTLComputePipelineState
    private let momentsPipeline: MTLComputePipelineState
    private let erode: MPSImageAreaMin
    private let dilate: MPSImageAreaMax
    private var textureCache: CVMetalTextureCache?

    private final class Slot {
        let maskA: MTLTexture
        let maskB: MTLTexture
        let acc: MTLBuffer
        init?(device: MTLDevice, width: Int, height: Int) {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .shared
            guard let a = device.makeTexture(descriptor: d) else { return nil }
            d.storageMode = .private
            guard let b = device.makeTexture(descriptor: d),
                  let acc = device.makeBuffer(length: 6 * 4, options: .storageModeShared) else { return nil }
            maskA = a; maskB = b; self.acc = acc
        }
    }

    private static let inFlight = 3
    private let semaphore = DispatchSemaphore(value: FrameProcessor.inFlight)
    private var slots: [Slot] = []
    private var slotSize = (0, 0)
    private var slotIndex = 0

    private let lock = NSLock()
    private var params = GPUParams(c0: .init(h: 0, s: 0, v: 0, hueTol: 0, satTol: 0, valTol: 0, enabled: 0, pad: 0),
                                   c1: .init(h: 0, s: 0, v: 0, hueTol: 0, satTol: 0, valTol: 0, enabled: 0, pad: 0),
                                   c2: .init(h: 0, s: 0, v: 0, hueTol: 0, satTol: 0, valTol: 0, enabled: 0, pad: 0))
    private var roi = GPUROI(ax: 0, ay: 0, bx: 0, by: 0, halfWidth: 0, useROI: 0)
    private var maskEvery = 24
    private var counter = 0

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: shaderSource, options: nil),
              let fc = lib.makeFunction(name: "classify"),
              let fm = lib.makeFunction(name: "moments"),
              let pc = try? device.makeComputePipelineState(function: fc),
              let pm = try? device.makeComputePipelineState(function: fm) else { return nil }
        self.device = device
        self.queue = queue
        classifyPipeline = pc
        momentsPipeline = pm
        erode = MPSImageAreaMin(device: device, kernelWidth: 3, kernelHeight: 3)
        dilate = MPSImageAreaMax(device: device, kernelWidth: 3, kernelHeight: 3)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
    }

    func update(params: GPUParams, roi: GPUROI) {
        lock.lock()
        self.params = params
        let (cx, cy, cr, ci, uc) = (self.roi.cx, self.roi.cy, self.roi.cr, self.roi.crIn, self.roi.useCircle)
        self.roi = roi
        self.roi.cx = cx; self.roi.cy = cy; self.roi.cr = cr; self.roi.crIn = ci; self.roi.useCircle = uc
        lock.unlock()
    }

    /// Restringe a segunda cor a um anel (entre innerRadius e radius) (centro e raio em pixels). `nil` desliga.
    func setCircle(center: CGPoint?, radius: Double, innerRadius: Double = 0) {
        lock.lock()
        if let c = center {
            roi.cx = Float(c.x); roi.cy = Float(c.y); roi.cr = Float(radius); roi.crIn = Float(innerRadius); roi.useCircle = 1
        } else {
            roi.useCircle = 0
        }
        lock.unlock()
    }

    /// De quantos em quantos frames copiar as máscaras para a CPU (ângulo da rampa e prévia).
    func setMaskInterval(_ n: Int) { lock.lock(); maskEvery = max(1, n); lock.unlock() }

    /// Processa um frame. A conclusão é chamada na ordem dos frames, numa thread do Metal.
    func process(_ pb: CVPixelBuffer, seq: UInt64, ptsNanos: Int64, completion: @escaping (FrameMeasurement) -> Void) {
        semaphore.wait()
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if slotSize != (w, h) {
            slots = (0..<FrameProcessor.inFlight).compactMap { _ in Slot(device: device, width: w, height: h) }
            slotSize = (w, h)
        }
        guard let cache = textureCache, slots.count == FrameProcessor.inFlight else { semaphore.signal(); return }
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, w, h, 0, &cvTex)
        guard let cvTex, let src = CVMetalTextureGetTexture(cvTex),
              let cb = queue.makeCommandBuffer() else { semaphore.signal(); return }

        let slot = slots[slotIndex]
        slotIndex = (slotIndex + 1) % slots.count
        memset(slot.acc.contents(), 0, 6 * 4)

        lock.lock()
        var p = params
        var r = roi
        counter += 1
        let wantMask = counter % maskEvery == 0
        lock.unlock()

        let grid = MTLSize(width: w, height: h, depth: 1)
        let tg = MTLSize(width: 16, height: 16, depth: 1)

        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(classifyPipeline)
            enc.setTexture(src, index: 0)
            enc.setTexture(slot.maskA, index: 1)
            enc.setBytes(&p, length: MemoryLayout<GPUParams>.stride, index: 0)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }
        // Abertura (erosão + dilatação) para remover pontinhos de ruído.
        erode.encode(commandBuffer: cb, sourceTexture: slot.maskA, destinationTexture: slot.maskB)
        dilate.encode(commandBuffer: cb, sourceTexture: slot.maskB, destinationTexture: slot.maskA)
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(momentsPipeline)
            enc.setTexture(slot.maskA, index: 0)
            enc.setBuffer(slot.acc, offset: 0, index: 0)
            enc.setBytes(&r, length: MemoryLayout<GPUROI>.stride, index: 1)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }

        cb.addCompletedHandler { [weak self] _ in
            let a = slot.acc.contents().bindMemory(to: UInt32.self, capacity: 6)
            let gn = Int(a[2]), bn = Int(a[5])
            var m = FrameMeasurement(
                seq: seq, ptsNanos: ptsNanos, width: w, height: h,
                greenCount: gn, green: gn > 0 ? CGPoint(x: Double(a[0]) / Double(gn), y: Double(a[1]) / Double(gn)) : .zero,
                blueCount: bn, blue: bn > 0 ? CGPoint(x: Double(a[3]) / Double(bn), y: Double(a[4]) / Double(bn)) : .zero,
                mask: nil)
            if wantMask {
                var data = Data(count: w * h * 4)
                data.withUnsafeMutableBytes {
                    slot.maskA.getBytes($0.baseAddress!, bytesPerRow: w * 4,
                                        from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                }
                m.mask = data
            }
            _ = cvTex // mantém a textura viva até o fim
            completion(m)
            self?.semaphore.signal()
        }
        cb.commit()
    }
}
