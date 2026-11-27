import MetalKit
import QuartzCore

// These layouts mirror RootLightShaders.metal, verified before creating any GPU resources.
private struct RootLightUniforms {
    var viewSize: SIMD2<Float>
    var origin: SIMD2<Float>
    var time: Float
    var dt: Float
    var particleCount: UInt32
    var intensity: Float = 0.5
}

private struct RootLightSampleGPU {
    var point: SIMD2<Float>
    var distance: Float
    var padding: Float = 0
}

private struct RootLightPathGPU {
    var color: SIMD4<Float>
    var start: UInt32
    var count: UInt32
    var length: Float
    var padding: Float = 0
}

private struct RootLightParticleGPU {
    var position = SIMD2<Float>.zero
    var velocity = SIMD2<Float>.zero
    var age: Float = 0
    var life: Float = 1
    var distance: Float = 0
    var speed: Float = 0
    var path: UInt32
    var kind: UInt32
    var seed: UInt32
    var born: UInt32 = 0
}

/// Only replays supplied paths. A particle's path index never changes during its lifetime.
final class RootLightRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let compute: MTLComputePipelineState
    private let particles: MTLRenderPipelineState
    private let blur: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let inflight = DispatchSemaphore(value: 3)
    private var pathBuffer: MTLBuffer?
    private var sampleBuffer: MTLBuffer?
    private var particleBuffer: MTLBuffer?
    private var particleCount = 0
    private var cachedPaths: [RootLightPolyline] = []
    private var cachedSelection: Set<String> = []
    private var selectedBounds: [CGRect] = []
    private var origin = CGPoint.zero
    private var scene: MTLTexture?
    private var bloomA: [MTLTexture] = []
    private var bloomB: [MTLTexture] = []
    private var time: Float = 0
    private var lastTime: CFTimeInterval?

    #if DEBUG
    static var submittedFrames = 0
    static var skippedFrames = 0
    static var encodingMilliseconds: [Double] = []
    static var gpuMilliseconds: [Double] = []
    static var targetBytes = 0
    static var activeParticles = 0
    static var playbackState = "uninitialized"
    #endif

    init?(view: MTKView) {
        assert(MemoryLayout<RootLightUniforms>.stride == 32)
        assert(MemoryLayout<RootLightSampleGPU>.stride == 16)
        assert(MemoryLayout<RootLightPathGPU>.stride == 32)
        assert(MemoryLayout<RootLightParticleGPU>.stride == 48)
        guard let device = view.device, let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue
        do {
            guard let function = library.makeFunction(name: "rootLightUpdate") else { return nil }
            compute = try device.makeComputePipelineState(function: function)
            func pipeline(_ vertex: String, _ fragment: String, format: MTLPixelFormat,
                          additive: Bool = false) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                let attachment = descriptor.colorAttachments[0]!
                attachment.pixelFormat = format
                attachment.isBlendingEnabled = additive
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .one
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            particles = try pipeline("rootLightParticleVertex", "rootLightParticleFragment",
                                     format: .rgba16Float, additive: true)
            blur = try pipeline("rootLightFullscreen", "rootLightBlur", format: .rgba16Float)
            composite = try pipeline("rootLightFullscreen", "rootLightComposite", format: view.colorPixelFormat)
        } catch {
            print("RootLightRenderer pipeline failure: \(error)")
            return nil
        }
        super.init()
    }

    func update(polylines: [RootLightPolyline], selectedIDs: Set<String>, origin: CGPoint) {
        self.origin = origin
        guard cachedPaths != polylines || cachedSelection != selectedIDs else { return }
        cachedPaths = polylines
        cachedSelection = selectedIDs
        let selected = polylines.filter { selectedIDs.contains($0.id) && $0.isValid }
        selectedBounds = selected.map { path in
            let xs = path.points.map(\.x)
            let ys = path.points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!,
                          height: ys.max()! - ys.min()!).insetBy(dx: -64, dy: -64)
        }
        var paths: [RootLightPathGPU] = []
        var samples: [RootLightSampleGPU] = []
        var seeds: [RootLightParticleGPU] = []
        for (index, path) in selected.enumerated() {
            paths.append(RootLightPathGPU(color: SIMD4(path.color, 1), start: UInt32(samples.count),
                                          count: UInt32(path.points.count), length: Float(path.length)))
            samples += zip(path.points, path.cumulativeLengths).map { point, distance in
                RootLightSampleGPU(point: SIMD2(Float(point.x), Float(point.y)), distance: Float(distance))
            }
            let riders = Int(min(2048, max(24, path.length / 6)))
            let aura = Int(min(768, max(12, path.length / 16)))
            // Stable FNV-1a identity, independent of array order and Swift's randomized Hasher.
            let identity = path.id.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
            for particle in 0..<(riders + aura) {
                seeds.append(RootLightParticleGPU(path: UInt32(index), kind: particle < riders ? 0 : 1,
                                                  seed: identity &+ UInt32(particle) &* 747796405))
            }
        }
        // New immutable uploads keep already submitted command buffers valid during selection changes.
        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            guard !values.isEmpty else { return nil }
            return values.withUnsafeBytes { bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            }
        }
        pathBuffer = buffer(paths)
        sampleBuffer = buffer(samples)
        particleBuffer = buffer(seeds)
        particleCount = pathBuffer != nil && sampleBuffer != nil && particleBuffer != nil ? seeds.count : 0
        #if DEBUG
        Self.activeParticles = particleCount
        #endif
    }

    func hasVisibleSelection(in size: CGSize) -> Bool {
        let viewport = CGRect(origin: origin, size: size)
        return particleCount > 0 && selectedBounds.contains { $0.intersects(viewport) }
    }

    func setRunning(_ running: Bool, view: MTKView) {
        guard view.isPaused == running else { return }
        view.isPaused = !running
        lastTime = nil
        // Hide the previously presented frame immediately, without requesting a clearing frame.
        view.layer.opacity = running ? 1 : 0
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        scene = nil
        bloomA = []
        bloomB = []
    }

    private func rebuildTargets(width: Int, height: Int) -> Bool {
        func target(_ width: Int, _ height: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                width: max(1, width), height: max(1, height), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        scene = target(width, height)
        bloomA = []
        bloomB = []
        var w = width
        var h = height
        // Same optimized three scales as the supplied renderer, 1/3, 1/6 and 1/12.
        for level in 0..<3 {
            let divisor = level == 0 ? 3 : 2
            w = max(1, w / divisor)
            h = max(1, h / divisor)
            guard let a = target(w, h), let b = target(w, h) else { return false }
            bloomA.append(a)
            bloomB.append(b)
        }
        #if DEBUG
        Self.targetBytes = (width * height + 2 * bloomA.reduce(0) { $0 + $1.width * $1.height }) * 8
        #endif
        return scene != nil
    }

    func draw(in view: MTKView) {
        guard !view.isPaused, let pathBuffer, let sampleBuffer, let particleBuffer,
              particleCount > 0, view.bounds.width > 1, view.bounds.height > 1 else { return }
        // Never block the main thread while the GPU is behind.
        guard inflight.wait(timeout: .now()) == .success else {
            #if DEBUG
            Self.skippedFrames += 1
            #endif
            return
        }
        guard let drawable = view.currentDrawable, let finalPass = view.currentRenderPassDescriptor,
              let command = queue.makeCommandBuffer() else { inflight.signal(); return }
        let started = CACurrentMediaTime()
        let size = view.drawableSize
        if scene?.width != Int(size.width) || scene?.height != Int(size.height) {
            guard rebuildTargets(width: Int(size.width), height: Int(size.height)) else {
                inflight.signal()
                return
            }
        }
        guard let scene, bloomB.count == 3 else { inflight.signal(); return }
        let semaphore = inflight
        command.addCompletedHandler { completed in
            semaphore.signal()
            #if DEBUG
            let duration = (completed.gpuEndTime - completed.gpuStartTime) * 1000
            DispatchQueue.main.async {
                if duration > 0, Self.gpuMilliseconds.count < 36000 { Self.gpuMilliseconds.append(duration) }
            }
            #endif
        }
        let dt = Float(min(started - (lastTime ?? started - 1.0 / 60), 0.05))
        lastTime = started
        time += dt
        var uniforms = RootLightUniforms(viewSize: SIMD2(Float(view.bounds.width), Float(view.bounds.height)),
            origin: SIMD2(Float(origin.x), Float(origin.y)), time: time, dt: dt, particleCount: UInt32(particleCount))
        guard let encoder = command.makeComputeCommandEncoder() else { inflight.signal(); return }
        encoder.setComputePipelineState(compute)
        encoder.setBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<RootLightUniforms>.stride, index: 1)
        encoder.setBuffer(pathBuffer, offset: 0, index: 2)
        encoder.setBuffer(sampleBuffer, offset: 0, index: 3)
        let groupSize = min(256, compute.maxTotalThreadsPerThreadgroup)
        encoder.dispatchThreadgroups(MTLSize(width: (particleCount + groupSize - 1) / groupSize, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: groupSize, height: 1, depth: 1))
        encoder.endEncoding()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = scene
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let render = command.makeRenderCommandEncoder(descriptor: pass) else { inflight.signal(); return }
        render.setRenderPipelineState(particles)
        render.setVertexBytes(&uniforms, length: MemoryLayout<RootLightUniforms>.stride, index: 0)
        render.setVertexBuffer(particleBuffer, offset: 0, index: 1)
        render.setVertexBuffer(pathBuffer, offset: 0, index: 2)
        render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: particleCount)
        render.endEncoding()
        var source = scene
        for level in 0..<3 {
            encodeBlur(command, from: source, to: bloomA[level], horizontal: true)
            encodeBlur(command, from: bloomA[level], to: bloomB[level], horizontal: false)
            source = bloomB[level]
        }
        guard let final = command.makeRenderCommandEncoder(descriptor: finalPass) else { inflight.signal(); return }
        final.setRenderPipelineState(composite)
        final.setFragmentTexture(scene, index: 0)
        for level in 0..<3 { final.setFragmentTexture(bloomB[level], index: level + 1) }
        final.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        final.endEncoding()
        command.present(drawable)
        command.commit()
        #if DEBUG
        Self.submittedFrames += 1
        if Self.encodingMilliseconds.count < 36000 {
            Self.encodingMilliseconds.append((CACurrentMediaTime() - started) * 1000)
        }
        #endif
    }

    private func encodeBlur(_ command: MTLCommandBuffer, from source: MTLTexture,
                            to destination: MTLTexture, horizontal: Bool) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = destination
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        var step = horizontal ? SIMD2<Float>(2 / Float(source.width), 0) : SIMD2<Float>(0, 2 / Float(source.height))
        encoder.setRenderPipelineState(blur)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentBytes(&step, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
