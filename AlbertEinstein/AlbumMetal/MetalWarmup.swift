#if DEBUG
import Metal

/// The designers' particle, light and bloom pipelines. Prewarm once while the album is being chosen.
nonisolated struct FlowPipelines: @unchecked Sendable {
    let device: MTLDevice
    let compute: MTLComputePipelineState
    let skeleton: MTLRenderPipelineState
    let particles: MTLRenderPipelineState
    let glow: MTLRenderPipelineState
    let blur: MTLRenderPipelineState
    let composite: MTLRenderPipelineState

    static let screenFormat: MTLPixelFormat = .bgra8Unorm
    static let hdrFormat: MTLPixelFormat = .rgba16Float

    static func build(_ device: MTLDevice) throws -> FlowPipelines {
        guard let library = device.makeDefaultLibrary(),
              let update = library.makeFunction(name: "updateParticles") else { throw MissingShader() }

        func render(_ vertex: String, _ fragment: String, additive: Bool, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            guard let vertex = library.makeFunction(name: vertex),
                  let fragment = library.makeFunction(name: fragment) else { throw MissingShader() }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            color.isBlendingEnabled = additive
            if additive {
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        return FlowPipelines(
            device: device,
            compute: try device.makeComputePipelineState(function: update),
            skeleton: try render("skeletonVertex", "skeletonFragment", additive: true, format: hdrFormat),
            particles: try render("particleVertex", "particleFragment", additive: true, format: hdrFormat),
            glow: try render("glowVertex", "glowFragment", additive: true, format: hdrFormat),
            blur: try render("fsVertex", "blurFragment", additive: false, format: hdrFormat),
            composite: try render("fsVertex", "compositeFragment", additive: false, format: screenFormat)
        )
    }

    private struct MissingShader: Error {}
}

enum MetalWarmup {
    static let pipelines = Task.detached(priority: .userInitiated) { () -> FlowPipelines? in
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do { return try FlowPipelines.build(device) }
        catch {
            NSLog("ALBUM_METAL pipeline error: %@", String(describing: error))
            return nil
        }
    }
}
#endif
