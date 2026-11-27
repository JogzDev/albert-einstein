#if DEBUG
import MetalKit

/// Draws the designers' particles and three bloom levels over the prepared album curves.
final class FlowRenderer: NSObject, MTKViewDelegate {
    private struct Geometry {
        let edges: [MTLBuffer]
        let nodes: MTLBuffer
        let children: MTLBuffer
        let edgeCount: Int
        let nodeCount: Int
        let growingEdge: Int?
        let riders: Int
        let particleCount: Int
    }

    private struct Targets {
        let scene: MTLTexture
        let horizontal: [MTLTexture]
        let vertical: [MTLTexture]
    }

    private let pipelines: FlowPipelines
    private let queue: MTLCommandQueue
    private let particles: MTLBuffer
    private let frameLimit = 3
    private let inflight = DispatchSemaphore(value: 3)
    private var graph: AlbumFlowScene?
    private var geometry: Geometry?
    private var targets: Targets?
    private var frame: UInt32 = 0
    private var time: Float = 0
    private var lastTime: CFTimeInterval?
    private var growthStart: CFTimeInterval?
    private var didReport = false

    var hasCurves: Bool { geometry != nil }

    init?(pipelines: FlowPipelines) {
        FlowLayoutCheck.verify()
        guard let queue = pipelines.device.makeCommandQueue(),
              let particles = pipelines.device.makeBuffer(
                length: 150_000 * MemoryLayout<GPUParticle>.stride, options: .storageModeShared
              ) else { return nil }
        self.pipelines = pipelines
        self.queue = queue
        self.particles = particles
        memset(particles.contents(), 0, particles.length)
        super.init()
    }

    func update(_ graph: AlbumFlowScene) {
        guard self.graph != graph else { return }
        if self.graph?.growingID != graph.growingID {
            growthStart = graph.growingID == nil ? nil : CACurrentMediaTime()
        }
        self.graph = graph
        didReport = false
        let data = graph.buffers()
        guard !data.edges.isEmpty, let nodes = buffer(data.nodes),
              let children = buffer(data.children.isEmpty ? [UInt32(0)] : data.children) else {
            geometry = nil
            return
        }

        // Only a newly growing edge changes during playback. Triple-buffer its updates.
        let slots = data.growing == nil ? 1 : frameLimit
        let edgeBuffers = (0..<slots).compactMap { _ in buffer(data.edges) }
        guard edgeBuffers.count == slots else {
            geometry = nil
            return
        }
        geometry = Geometry(
            edges: edgeBuffers, nodes: nodes, children: children, edgeCount: data.edges.count,
            nodeCount: data.nodes.count, growingEdge: data.growing, riders: data.riders,
            particleCount: min(150_000, data.riders + 1_400 + data.nodes.count * 190)
        )
    }

    private func buffer<T>(_ values: [T]) -> MTLBuffer? {
        values.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress, !pointer.isEmpty else { return nil }
            return pipelines.device.makeBuffer(
                bytes: base, length: pointer.count * MemoryLayout<T>.stride, options: .storageModeShared
            )
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let geometry, view.bounds.width > 0, view.bounds.height > 0,
              inflight.wait(timeout: .now()) == .success else { return }
        let semaphore = inflight
        var submitted = false
        defer { if !submitted { semaphore.signal() } }
        guard let drawable = view.currentDrawable, let commands = queue.makeCommandBuffer(),
              let targets = targets(width: drawable.texture.width, height: drawable.texture.height) else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - (lastTime ?? now), 1.0 / 240.0), 1.0 / 20.0))
        lastTime = now
        time += dt

        let edges = geometry.edges[Int(frame) % geometry.edges.count]
        if let index = geometry.growingEdge, let growthStart {
            let progress = Float(min(max((now - growthStart) / AlbumFlowScene.growthDuration, 0), 1))
            edges.contents().bindMemory(to: GPUEdge.self, capacity: geometry.edgeCount)[index].growth =
                1 - pow(1 - progress, 3)
        }

        var uniforms = FlowUniforms()
        uniforms.viewSize = SIMD2(Float(view.bounds.width), Float(view.bounds.height))
        uniforms.cam = uniforms.viewSize * 0.5
        uniforms.pixelScale = Float(drawable.texture.width) / uniforms.viewSize.x
        uniforms.time = time
        uniforms.dt = dt
        uniforms.frame = frame
        uniforms.edgeCount = UInt32(geometry.edgeCount)
        uniforms.nodeCount = UInt32(geometry.nodeCount)
        uniforms.riderCount = UInt32(geometry.riders)
        uniforms.particleCount = UInt32(geometry.particleCount)
        uniforms.intensity = 0.36
        frame &+= 1

        if let compute = commands.makeComputeCommandEncoder() {
            compute.setComputePipelineState(pipelines.compute)
            compute.setBuffer(particles, offset: 0, index: 0)
            compute.setBytes(&uniforms, length: MemoryLayout<FlowUniforms>.stride, index: 1)
            compute.setBuffer(edges, offset: 0, index: 2)
            compute.setBuffer(geometry.children, offset: 0, index: 3)
            compute.setBuffer(geometry.nodes, offset: 0, index: 4)
            let width = min(pipelines.compute.maxTotalThreadsPerThreadgroup, 256)
            let count = (geometry.particleCount + width - 1) / width
            compute.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
            compute.endEncoding()
        }

        if let render = commands.makeRenderCommandEncoder(descriptor: pass(to: targets.scene, clear: true)) {
            let length = MemoryLayout<FlowUniforms>.stride
            render.setVertexBytes(&uniforms, length: length, index: 0)
            render.setFragmentBytes(&uniforms, length: length, index: 0)

            render.setRenderPipelineState(pipelines.skeleton)
            render.setVertexBuffer(edges, offset: 0, index: 1)
            render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 82, instanceCount: geometry.edgeCount)

            render.setRenderPipelineState(pipelines.glow)
            render.setVertexBuffer(geometry.nodes, offset: 0, index: 1)
            render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: geometry.nodeCount)

            render.setRenderPipelineState(pipelines.particles)
            render.setVertexBuffer(particles, offset: 0, index: 1)
            render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: geometry.particleCount)
            render.endEncoding()
        }

        var source = targets.scene
        for (horizontal, vertical) in zip(targets.horizontal, targets.vertical) {
            blur(commands, source: source, output: horizontal, horizontal: true)
            blur(commands, source: horizontal, output: vertical, horizontal: false)
            source = vertical
        }

        if let render = commands.makeRenderCommandEncoder(descriptor: pass(to: drawable.texture)) {
            render.setRenderPipelineState(pipelines.composite)
            render.setFragmentTexture(targets.scene, index: 0)
            for (index, texture) in targets.vertical.enumerated() {
                render.setFragmentTexture(texture, index: index + 1)
            }
            render.setFragmentBytes(&uniforms, length: MemoryLayout<FlowUniforms>.stride, index: 0)
            render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            render.endEncoding()
        }

        let report = UserDefaults.standard.bool(forKey: "demoAlbumMetalCheck") && !didReport
        didReport = true
        let edgeCount = geometry.edgeCount
        commands.addCompletedHandler { completed in
            defer { semaphore.signal() }
            if report {
                let success = completed.status == .completed
                NSLog("ALBUM_METAL %@ edges=%d", success ? "passed" : "failed", edgeCount)
            }
        }
        commands.present(drawable)
        submitted = true
        commands.commit()
    }

    private func pass(to texture: MTLTexture, clear: Bool = false) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.loadAction = clear ? .clear : .dontCare
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        color.storeAction = .store
        return pass
    }

    private func blur(_ commands: MTLCommandBuffer, source: MTLTexture, output: MTLTexture, horizontal: Bool) {
        guard let render = commands.makeRenderCommandEncoder(descriptor: pass(to: output)) else { return }
        var step = horizontal ? SIMD2<Float>(2 / Float(source.width), 0) : SIMD2<Float>(0, 2 / Float(source.height))
        render.setRenderPipelineState(pipelines.blur)
        render.setFragmentTexture(source, index: 0)
        render.setFragmentBytes(&step, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
    }

    private func targets(width: Int, height: Int) -> Targets? {
        if let targets, targets.scene.width == width, targets.scene.height == height { return targets }
        func texture(_ w: Int, _ h: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: FlowPipelines.hdrFormat, width: max(w, 1), height: max(h, 1), mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return pipelines.device.makeTexture(descriptor: descriptor)
        }
        guard let scene = texture(width, height) else { return nil }
        var horizontal: [MTLTexture] = []
        var vertical: [MTLTexture] = []
        for scale in [3, 6, 12] {
            guard let first = texture(width / scale, height / scale),
                  let second = texture(width / scale, height / scale) else { return nil }
            horizontal.append(first)
            vertical.append(second)
        }
        let newTargets = Targets(scene: scene, horizontal: horizontal, vertical: vertical)
        targets = newTargets
        return newTargets
    }
}
#endif
