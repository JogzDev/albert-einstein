#if DEBUG
import simd

// Estes layouts precisam bater byte a byte com as structs de FlowShaders.metal.

nonisolated struct EloFlowUniforms {
    // verde-menta claro (perto da raiz) -> verde -> verde-folha (pontas)
    var colHead = SIMD4<Float>(0.86, 1.0, 0.88, 1.0)
    var colMid = SIMD4<Float>(0.40, 0.74, 0.30, 1.0)
    var colTail = SIMD4<Float>(0.55, 0.86, 0.34, 1.0)   // só tons de verde
    var viewSize = SIMD2<Float>.zero
    var cam = SIMD2<Float>.zero
    var zoom: Float = 1
    var time: Float = 0
    var dt: Float = 0
    var pixelScale: Float = 1
    var particleCount: UInt32 = 0
    var edgeCount: UInt32 = 0
    var nodeCount: UInt32 = 0
    var frame: UInt32 = 0
    var turbMag: Float = 46
    var turbFreq: Float = 0.011
    var turbSpring: Float = 1.25
    var intensity: Float = 0.75          // menos partículas: cada uma um pouco mais visível
    var riderCount: UInt32 = 0
    var bloomStrength: Float = 0.7
    var wind = SIMD2<Float>.zero
}

nonisolated struct EloGPUParticle {
    var pos = SIMD2<Float>.zero
    var prev = SIMD2<Float>.zero
    var lateral = SIMD2<Float>.zero
    var vel = SIMD2<Float>.zero
    var age: Float = 1
    var life: Float = 1
    var t: Float = 0
    var speed: Float = 0
    var edge: UInt32 = 0
    var kind: UInt32 = 0
    var seed: UInt32 = 0
    var pad: UInt32 = 0
    var tone: Float = 0
    var pad2: Float = 0
    var boost: Float = 0
}

nonisolated struct EloGPUEdge {
    var p0 = SIMD2<Float>.zero
    var p1 = SIMD2<Float>.zero
    var p2 = SIMD2<Float>.zero
    var p3 = SIMD2<Float>.zero
    var growth: Float = 0
    var length: Float = 0
    var childStart: UInt32 = 0
    var childCount: UInt32 = 0
    var cdf: Float = 0
    var pad: Float = 0
    var tone0: Float = 0
    var tone1: Float = 0
    var dist0: Float = 0   // distância absoluta ao núcleo no início / fim da aresta (pulsos da linha)
    var dist1: Float = 0
}

nonisolated struct EloGPUNode {
    var pos = SIMD2<Float>.zero
    var radius: Float = 0
    var appear: Float = 0
    var selected: Float = 0
    var phase: Float = 0
    var pad = SIMD2<Float>.zero
}

nonisolated enum EloFlowLayoutCheck {
    static func verify() {
        assert(MemoryLayout<EloFlowUniforms>.stride == 128, "FlowUniforms")
        assert(MemoryLayout<EloGPUParticle>.stride == 80, "GPUParticle")
        assert(MemoryLayout<EloGPUEdge>.stride == 72, "GPUEdge")
        assert(MemoryLayout<EloGPUNode>.stride == 32, "GPUNode")
    }
}

#endif
