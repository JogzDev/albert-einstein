#if DEBUG
import Metal
import QuartzCore

/// Os estados de pipeline do fluxo (compute + renders). Criá-los obriga o compilador de
/// shaders do Metal (MTLCompilerService) a gerar o código da GPU, e isso leva centenas de ms.
nonisolated struct EloFlowPipelines {
    let compute: MTLComputePipelineState
    let skeleton: MTLRenderPipelineState
    let particle: MTLRenderPipelineState
    let glow: MTLRenderPipelineState
    let blur: MTLRenderPipelineState
    let composite: MTLRenderPipelineState
    /// Rastro de luz: soma o brilho atual ao que já estava, que vai apagando (cor de mistura).
    let trail: MTLRenderPipelineState
    /// Luz dos ramos (faixas largas ao longo de cada ramo), para acender a grama.
    let branchLight: MTLRenderPipelineState

    static let screenFormat: MTLPixelFormat = .bgra8Unorm
    static let hdrFormat: MTLPixelFormat = .rgba16Float

    static func build(device: MTLDevice) throws -> EloFlowPipelines {
        guard let lib = device.makeDefaultLibrary(),
              let fn = lib.makeFunction(name: "elo_updateParticles")
        else { throw NSError(domain: "FlowPipelines", code: 1) }

        func make(_ v: String, _ f: String, _ format: MTLPixelFormat, additive: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            let ca = d.colorAttachments[0]!
            ca.pixelFormat = format
            if additive {
                ca.isBlendingEnabled = true
                ca.sourceRGBBlendFactor = .one
                ca.destinationRGBBlendFactor = .one
                ca.sourceAlphaBlendFactor = .one
                ca.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }

        return EloFlowPipelines(
            compute: try device.makeComputePipelineState(function: fn),
            skeleton: try make("elo_skeletonVertex", "elo_skeletonFragment", hdrFormat, additive: true),
            particle: try make("elo_particleVertex", "elo_particleFragment", hdrFormat, additive: true),
            glow: try make("elo_glowVertex", "elo_glowFragment", hdrFormat, additive: true),
            blur: try make("elo_fsVertex", "elo_blurFragment", hdrFormat, additive: false),
            composite: try make("elo_fsVertex", "elo_compositeFragment", screenFormat, additive: false),
            trail: try {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: "elo_fsVertex")
                d.fragmentFunction = lib.makeFunction(name: "elo_blurFragment")
                let ca = d.colorAttachments[0]!
                ca.pixelFormat = hdrFormat
                ca.isBlendingEnabled = true
                ca.sourceRGBBlendFactor = .one
                ca.destinationRGBBlendFactor = .blendColor     // o que já estava × fator de apagar
                ca.sourceAlphaBlendFactor = .one
                ca.destinationAlphaBlendFactor = .zero
                return try device.makeRenderPipelineState(descriptor: d)
            }(),
            branchLight: try make("elo_branchLightVertex", "elo_branchLightFragment", hdrFormat, additive: true))
    }
}

/// Serializa a preparação dos shaders e dos renderizadores fora da thread principal.
nonisolated final class EloMetalWarmup {
    nonisolated(unsafe) static let shared = EloMetalWarmup()

    private let queue = DispatchQueue(label: "MetalWarmup", qos: .userInitiated)
    private var cache: [UInt64: EloFlowPipelines] = [:]

    private init() {}

    func warmUp() {
        queue.async { [self] in
            if let device = MTLCreateSystemDefaultDevice() {
                _ = pipelines(for: device)
            }
        }
    }

    func prepareRenderer(device: MTLDevice, scene: MemoryScene, completion: @escaping (EloFlowRenderer?) -> Void) {
        queue.async { [self] in
            let renderer = pipelines(for: device).flatMap { EloFlowRenderer(device: device, scene: scene, pipelines: $0) }
            DispatchQueue.main.async { completion(renderer) }
        }
    }

    private func pipelines(for device: MTLDevice) -> EloFlowPipelines? {
        if let cached = cache[device.registryID] { return cached }
        let started = CACurrentMediaTime()
        do {
            let result = try EloFlowPipelines.build(device: device)
            cache[device.registryID] = result
            NSLog("MetalWarmup: shaders prontos em %.0f ms", (CACurrentMediaTime() - started) * 1000)
            return result
        } catch {
            NSLog("MetalWarmup: falhou: \(error)")
            return nil
        }
    }
}
#endif
