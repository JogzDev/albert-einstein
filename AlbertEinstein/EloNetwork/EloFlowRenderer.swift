import MetalKit
import QuartzCore
import simd

/// Desenha o fluxo de partículas da rede: compute (simulação) + cena aditiva + bloom + composição.
/// Desenha o fluxo de partículas da rede FORA da tela: compute (simulação) + cena aditiva +
/// bloom + composição numa textura que o SceneKit pinta no chão da floresta, por baixo da
/// árvore. Também acumula um "rastro" borrado que vai apagando: é a luz que as partículas
/// deixam na grama.
///
/// Duas threads: `step` roda na principal (simulação do modelo + envio dos dados para a GPU);
/// `encode` roda na thread de desenho do SceneKit, na mesma fila de comandos dele, então a
/// textura fica pronta antes de o chão ser desenhado.
nonisolated final class EloFlowRenderer {

    private let device: MTLDevice
    let scene: MemoryScene

    private let computePSO: MTLComputePipelineState
    private let particlePSO: MTLRenderPipelineState
    private let glowPSO: MTLRenderPipelineState
    private let blurPSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let branchLightPSO: MTLRenderPipelineState

    private let maxParticles = 150_000
    /// Partículas por linha: normal, linha acesa (pessoa tocada) e demais linhas nesse momento.
    private static let calmRiders = 300
    private static let litRiders = 1_050
    private static let offRiders = 100
    // A visualização em foco acrescenta um nó por pessoa às fotos da rede.
    private static let maxNodes = MemoryScene.maxNodes + FocusPeople.maxPeople
    /// Ramos + relações (cada foto tem um ramo e até 3 relações).
    private static let maxEdges = maxNodes * 4
    private var weights = [Float](repeating: 0, count: maxEdges)
    private let maxChildren = 4096
    private let ring = 3

    private let particleBuffer: MTLBuffer
    private var edgeBuffers: [MTLBuffer] = []
    private var nodeBuffers: [MTLBuffer] = []
    private var childBuffers: [MTLBuffer] = []

    // alvos internos: cena (resolução cheia) + 3 níveis de bloom (1/3, 1/6, 1/12), ping-pong H/V
    private var sceneTex: MTLTexture?
    private var bloomA: [MTLTexture] = []
    private var bloomB: [MTLTexture] = []

    // Travessia do grafo (distâncias à raiz e ligações que saem de cada nó): depende da
    // topologia, não do quadro. Refazê-la 60x por segundo era puro desperdício em redes grandes.
    private var cachedDist: [Float] = []
    private var cachedMaxDist: Float = 1
    private var cachedOutgoing: [[Int]] = []
    private var graphStamp = -1
    private var graphTime: Double = 0

    private var frame: UInt32 = 0
    private var time: Float = 0
    private var lastTime = CACurrentMediaTime()

    // passagem de quadros entre as threads
    private struct Frame {
        let slot: Int
        var u: EloFlowUniforms
        let nodes: Int
        let edges: Int
        let active: Int
    }
    private let lock = NSLock()
    private var pending: Frame?
    private var busy = [false, false, false]

    init?(device: MTLDevice, scene: MemoryScene, pipelines: EloFlowPipelines) {
        EloFlowLayoutCheck.verify()
        self.device = device
        self.scene = scene

        computePSO = pipelines.compute
        particlePSO = pipelines.particle
        glowPSO = pipelines.glow
        blurPSO = pipelines.blur
        compositePSO = pipelines.composite
        branchLightPSO = pipelines.branchLight

        // partículas: todas "não nascidas" (pad = 0); o compute faz o primeiro nascimento
        let pStride = MemoryLayout<EloGPUParticle>.stride
        guard let pbuf = device.makeBuffer(length: pStride * maxParticles, options: .storageModeShared) else { return nil }
        let pp = pbuf.contents().bindMemory(to: EloGPUParticle.self, capacity: maxParticles)
        // The shader hashes the seeds, so a single random offset suffices for the whole buffer.
        let seed = UInt32.random(in: 0...UInt32.max)
        for i in 0..<maxParticles {
            var p = EloGPUParticle()
            p.seed = seed &+ UInt32(i)
            pp[i] = p
        }
        particleBuffer = pbuf

        for _ in 0..<ring {
            guard let e = device.makeBuffer(length: MemoryLayout<EloGPUEdge>.stride * Self.maxEdges, options: .storageModeShared),
                  let n = device.makeBuffer(length: MemoryLayout<EloGPUNode>.stride * Self.maxNodes, options: .storageModeShared),
                  let c = device.makeBuffer(length: MemoryLayout<UInt32>.stride * maxChildren, options: .storageModeShared)
            else { return nil }
            edgeBuffers.append(e)
            nodeBuffers.append(n)
            childBuffers.append(c)
        }
    }

    private func makeTarget(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                         width: max(w, 1), height: max(h, 1),
                                                         mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private func rebuildTargets(width: Int, height: Int) -> Bool {
        guard width > 1, height > 1, let target = makeTarget(width, height) else { return false }
        var nextA: [MTLTexture] = []
        var nextB: [MTLTexture] = []
        var w = width, h = height
        for i in 0..<3 {
            let f = i == 0 ? 3 : 2
            w = max(w / f, 1)
            h = max(h / f, 1)
            guard let a = makeTarget(w, h), let b = makeTarget(w, h) else { return false }
            nextA.append(a)
            nextB.append(b)
        }
        sceneTex = target
        bloomA = nextA
        bloomB = nextB
        return true
    }

    // MARK: Thread principal

    /// Avança o modelo e prepara um quadro para a GPU. `viewSize` em pontos.
    func step(viewSize: SIMD2<Float>, pixelScale: Float, particleScale: Float) {
        let now = CACurrentMediaTime()
        let dt = Float(min(max(now - lastTime, 1.0 / 240.0), 1.0 / 20.0))
        lastTime = now
        time += dt
        if viewSize.x > 1, viewSize.y > 1,
           (scene.viewSize.x > scene.viewSize.y) != (viewSize.x > viewSize.y) {
            scene.autoFit = true
        }
        scene.viewSize = viewSize
        scene.update(dt: dt)

        // um conjunto de buffers livre (a GPU ainda pode estar lendo os outros)
        lock.lock()
        let slot = busy.firstIndex(of: false)
        if let slot { busy[slot] = true }
        lock.unlock()
        guard let slot else { return }

        let counts = upload(slot: slot, particleScale: particleScale)

        var u = EloFlowUniforms()
        u.viewSize = scene.viewSize
        u.cam = scene.cam
        u.zoom = scene.zoom
        u.time = time
        u.dt = dt
        u.pixelScale = pixelScale
        u.particleCount = UInt32(counts.active)
        u.riderCount = UInt32(counts.riders)
        u.edgeCount = UInt32(counts.edges)
        u.nodeCount = UInt32(counts.nodes)
        u.frame = frame
        frame &+= 1

        // balançar o celular: mais brilho, mais bloom e mais agitação no fluxo
        // sempre lê (o nível decai), mas só usa se a pessoa quiser a rede reagindo ao movimento
        let shakeRaw = ShakeMonitor.shared.level(dt: dt)
        let shake = AppSettings.motionReactive ? shakeRaw : 0
        u.intensity *= 1 + 1.2 * shake
        u.bloomStrength += 0.9 * shake
        u.turbMag *= 1 + 0.9 * shake

        lock.lock()
        if let old = pending { busy[old.slot] = false }      // quadro que a GPU não chegou a pegar
        pending = Frame(slot: slot, u: u, nodes: counts.nodes, edges: counts.edges, active: counts.active)
        lock.unlock()
    }

    // MARK: Thread de desenho

    /// Desenha o último quadro preparado em `output` (rede) e a luz dos ramos em `trail`.
    func encode(queue: MTLCommandQueue, output: MTLTexture, trail: MTLTexture) {
        lock.lock()
        let f = pending
        pending = nil
        lock.unlock()
        guard let f else { return }
        let release: () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.busy[f.slot] = false; self.lock.unlock()
        }
        guard let cb = queue.makeCommandBuffer() else { release(); return }
        cb.addCompletedHandler { _ in release() }

        if sceneTex?.width != output.width || sceneTex?.height != output.height {
            guard rebuildTargets(width: output.width, height: output.height) else { cb.commit(); return }
        }
        guard let sceneTex else { cb.commit(); return }
        var u = f.u
        let slot = f.slot

        // --- compute ---
        if f.active > 0, let ce = cb.makeComputeCommandEncoder() {
            ce.setComputePipelineState(computePSO)
            ce.setBuffer(particleBuffer, offset: 0, index: 0)
            ce.setBytes(&u, length: MemoryLayout<EloFlowUniforms>.stride, index: 1)
            ce.setBuffer(edgeBuffers[slot], offset: 0, index: 2)
            ce.setBuffer(childBuffers[slot], offset: 0, index: 3)
            ce.setBuffer(nodeBuffers[slot], offset: 0, index: 4)
            // dispatchThreadgroups funciona em todas as GPUs (o simulador não tem
            // "non-uniform threadgroup size"); o kernel descarta o que sobra.
            let tg = min(computePSO.maxTotalThreadsPerThreadgroup, 256)
            let groups = (f.active + tg - 1) / tg
            ce.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
            ce.endEncoding()
        }

        // --- cena (aditiva, HDR) ---
        let scenePass = MTLRenderPassDescriptor()
        scenePass.colorAttachments[0].texture = sceneTex
        scenePass.colorAttachments[0].loadAction = .clear
        scenePass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        scenePass.colorAttachments[0].storeAction = .store
        if let re = cb.makeRenderCommandEncoder(descriptor: scenePass) {
            if f.active > 0 {
                re.setRenderPipelineState(particlePSO)
                re.setVertexBytes(&u, length: MemoryLayout<EloFlowUniforms>.stride, index: 0)
                re.setVertexBuffer(particleBuffer, offset: 0, index: 1)
                re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: f.active)
            }
            re.endEncoding()
        }

        // --- bloom: 3 níveis, cada um com blur horizontal + vertical ---
        var source: MTLTexture = sceneTex
        for level in 0..<bloomA.count {
            blur(cb, from: source, to: bloomA[level], horizontal: true)
            blur(cb, from: bloomA[level], to: bloomB[level], horizontal: false)
            source = bloomB[level]
        }

        // --- composição na textura da rede ---
        let outPass = MTLRenderPassDescriptor()
        outPass.colorAttachments[0].texture = output
        outPass.colorAttachments[0].loadAction = .dontCare
        outPass.colorAttachments[0].storeAction = .store
        if bloomB.count == 3, let re = cb.makeRenderCommandEncoder(descriptor: outPass) {
            re.setRenderPipelineState(compositePSO)
            re.setFragmentTexture(sceneTex, index: 0)
            re.setFragmentTexture(bloomB[0], index: 1)
            re.setFragmentTexture(bloomB[1], index: 2)
            re.setFragmentTexture(bloomB[2], index: 3)
            re.setFragmentBytes(&u, length: MemoryLayout<EloFlowUniforms>.stride, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            re.endEncoding()
        }

        // --- luz dos ramos: faixas ao longo de cada ramo (sem bola de luz nas fotos).
        // É a luz que a grama recebe (só onde a rede passa), refeita a cada quadro. ---
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = trail
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if let re = cb.makeRenderCommandEncoder(descriptor: pass) {
            if f.edges > 0 {
                re.setRenderPipelineState(branchLightPSO)
                re.setVertexBytes(&u, length: MemoryLayout<EloFlowUniforms>.stride, index: 0)
                re.setVertexBuffer(edgeBuffers[slot], offset: 0, index: 1)
                re.setFragmentBytes(&u, length: MemoryLayout<EloFlowUniforms>.stride, index: 0)
                re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: (40 + 1) * 2, instanceCount: f.edges)
            }
            re.endEncoding()
        }

        cb.commit()
    }

    private func blur(_ cb: MTLCommandBuffer, from src: MTLTexture, to dst: MTLTexture, horizontal: Bool) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dst
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let re = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        var step = horizontal
            ? SIMD2<Float>(2.0 / Float(src.width), 0)
            : SIMD2<Float>(0, 2.0 / Float(src.height))
        re.setRenderPipelineState(blurPSO)
        re.setFragmentTexture(src, index: 0)
        re.setFragmentBytes(&step, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        re.endEncoding()
    }

    // MARK: Upload do modelo para a GPU

    private func upload(slot: Int, particleScale: Float) -> (nodes: Int, edges: Int, active: Int, riders: Int) {
        let nodes = scene.nodes
        let nodeCount = min(nodes.count, Self.maxNodes)

        let np = nodeBuffers[slot].contents().bindMemory(to: EloGPUNode.self, capacity: Self.maxNodes)
        for i in 0..<nodeCount {
            let n = nodes[i]
            let emits = scene.auraNodes.contains(n.id)
            np[i] = EloGPUNode(pos: n.pos,
                            radius: n.radius,
                            appear: n.appear * (1 - n.hide),
                            selected: scene.selectedID == n.id ? 1 : 0,
                            phase: Float(n.id) * 1.7,
                            // A aura do núcleo acompanha o crescimento e o recolhimento da rede
                            // e fica transparente junto com a árvore no foco.
                            pad: SIMD2<Float>(emits ? (1 - n.hide) * scene.auraLevel : 0,
                                              scene.hasCore ? 1 : 0))
        }

        let sceneLinks = scene.links
        let links = sceneLinks.allSatisfy { $0.a < nodeCount && $0.b < nodeCount }
            ? sceneLinks.prefix(Self.maxEdges)
            : sceneLinks.filter { $0.a < nodeCount && $0.b < nodeCount }.prefix(Self.maxEdges)
        let edgeCount = links.count
        let ep = edgeBuffers[slot].contents().bindMemory(to: EloGPUEdge.self, capacity: Self.maxEdges)
        let cp = childBuffers[slot].contents().bindMemory(to: UInt32.self, capacity: maxChildren)

        // distância percorrida (pelas ligações) desde a raiz de cada grupo: colore e faz as ondas
        // do fluxo. Recalculada só quando a rede muda (ou de meio em meio segundo).
        let stamp = edgeCount &* 1000 &+ nodeCount
        let now = CACurrentMediaTime()
        if graphStamp != stamp || now - graphTime > 0.5 {
            graphStamp = stamp
            graphTime = now
            var adj = [[(to: Int, len: Float)]](repeating: [], count: max(nodeCount, 1))
            var outgoing = [[Int]](repeating: [], count: max(nodeCount, 1))
            for (e, l) in links.enumerated() {
                let len = simd_length(nodes[l.b].pos - nodes[l.a].pos) * 1.12
                adj[l.a].append((l.b, len))
                adj[l.b].append((l.a, len))
                outgoing[l.a].append(e)
            }
            var dist = [Float](repeating: -1, count: max(nodeCount, 1))
            // raiz de cada grupo: o núcleo (se há) ou, sem núcleo, a foto mais central do grupo,
            // para o degradê (claro no meio, laranja nas pontas) funcionar como na rede com núcleo
            var roots: [Int] = []
            var seenComp = [Bool](repeating: false, count: max(nodeCount, 1))
            for start in 0..<nodeCount where !seenComp[start] {
                var members = [start]
                seenComp[start] = true
                var qi = 0
                while qi < members.count {
                    let cur = members[qi]; qi += 1
                    for (to, _) in adj[cur] where !seenComp[to] { seenComp[to] = true; members.append(to) }
                }
                if scene.hasCore && members.contains(0) {
                    roots.append(0)
                } else {
                    let c = members.reduce(SIMD2<Float>.zero) { $0 + nodes[$1].pos } / Float(members.count)
                    roots.append(members.min { simd_distance(nodes[$0].pos, c) < simd_distance(nodes[$1].pos, c) } ?? start)
                }
            }
            for root in roots where dist[root] < 0 {
                dist[root] = 0
                var queue = [root]
                var qi = 0
                while qi < queue.count {
                    let cur = queue[qi]; qi += 1
                    for (to, len) in adj[cur] where dist[to] < 0 {
                        dist[to] = dist[cur] + len
                        queue.append(to)
                    }
                }
            }
            cachedDist = dist
            cachedMaxDist = max(dist.max() ?? 1, 1)
            cachedOutgoing = outgoing
        }
        let dist = cachedDist
        let maxDist = cachedMaxDist
        let outgoing = cachedOutgoing
        guard dist.count >= nodeCount, outgoing.count >= nodeCount else {
            return (nodeCount, 0, 0, 0)
        }

        let thickness: Float = 1
        var childCursor = 0
        var total: Float = 0
        var plain: Float = 0              // o mesmo total sem a densidade de cada linha
        var visibleEdges: Float = 0

        for (e, l) in links.enumerated() {
            let na = nodes[l.a], nb = nodes[l.b]
            let a = na.pos
            let b = nb.pos
            let d = b - a
            let len = max(simd_length(d), 1)
            let dir = d / len
            let nrm = SIMD2<Float>(-dir.y, dir.x)
            let breathe = sin(time * 0.7 + Float(e) * 1.9) * 0.05
            let bend = (l.bend * (l.kind == .tree ? 0.45 : 0.3) + breathe) * len

            let remaining = 1 - l.growth
            let g = 1 - remaining * remaining * remaining
            var edge = EloGPUEdge()
            edge.p0 = a
            edge.p1 = a + d * 0.30 + nrm * bend
            edge.p2 = a + d * 0.70 - nrm * bend * 0.7
            edge.p3 = b
            edge.growth = g
            edge.length = len * 1.12
            // tom = 10 * tipo + distância normalizada à raiz (o shader decodifica os dois):
            // todas as ligações seguem o degradê do micélio; a relação só tinge de leve.
            // 0 = ramo, 9 = ligação fraca, 1...5 = relação real (quanto mais forte, maior o número)
            // Foco: 7 = escurecida (pessoa não escolhida); 6 = sumindo (a fração é o quanto se vê)
            let dimmed = scene.dimmedNodes.contains(l.a) || scene.dimmedNodes.contains(l.b)
            let fadeE = max(na.hide, nb.hide)
            // pessoa tocada: 10 = linha das fotos dela (acesa); 11 = as demais (apagadas)
            let focusing = !scene.litPhotoNodes.isEmpty
            let lit = focusing && (scene.litPhotoNodes.contains(l.a) || scene.litPhotoNodes.contains(l.b))
            let kindCode: Float
            if dimmed { kindCode = 7 }
            else if focusing { kindCode = lit ? 10 : 11 }
            else {
                switch l.kind {
                case .tree: kindCode = 0
                case .loose: kindCode = 9
                default: kindCode = 1 + (min(max(l.strength, 0), 1) * 4).rounded()
                }
            }
            edge.tone0 = kindCode * 10 + min(dist[l.a] / maxDist, 1)
            edge.tone1 = kindCode * 10 + min(dist[l.b] / maxDist, 1)
            if fadeE > 0.001 {
                let seen = max(0, min(1, 1 - fadeE))
                edge.tone0 = 60 + seen
                edge.tone1 = 60 + seen
            }
            edge.dist0 = dist[l.a]
            edge.dist1 = dist[l.b]
            // espessura: o tronco (ligado ao núcleo) é grosso; ramos de fora e relações afinam
            switch l.kind {
            case .tree: edge.pad = 1 / pow(Float(max(nb.depth, 1)), 0.8)
            case .loose: edge.pad = 0.2
            default: edge.pad = 0.3 + 0.2 * l.strength     // relação real: fio fino como os ramos
            }
            edge.pad *= thickness                          // ajuste "grossura dos ramos"

            // ao chegar em b, a partícula segue por uma ligação que sai de b
            edge.childStart = UInt32(childCursor)
            for c in outgoing[l.b] where childCursor < maxChildren {
                cp[childCursor] = UInt32(c)
                childCursor += 1
            }
            edge.childCount = UInt32(childCursor) - edge.childStart

            var w = edge.length * max(g, 0.05) * (0.4 + 1.2 * edge.pad)
            if dimmed { w *= 0.3 }             // menos partículas: mais apagada
            let visibility = max(0, 1 - fadeE)
            w *= visibility
            visibleEdges += visibility
            // densidade cheia só nas linhas acesas; as demais correm com poucas partículas
            let perEdge = !focusing ? Self.calmRiders : (lit ? Self.litRiders : Self.offRiders)
            weights[e] = w * Float(perEdge) / Float(Self.calmRiders)
            total += weights[e]
            plain += w
            ep[e] = edge
        }
        var acc: Float = 0
        for e in 0..<edgeCount {
            acc += weights[e]
            ep[e].cdf = total > 0 ? acc / total : 1
        }

        // riders crescem com o comprimento da rede; a aura, com o número de nós
        // `total / plain` é o quanto a densidade de cada linha muda a quantidade
        let share = plain > 0 ? total / plain : 0
        let riders = min(Int(visibleEdges * Float(Self.calmRiders) * share), maxParticles)
        // a nuvem só existe em volta dos selecionados; sem seleção, nenhuma partícula é calculada
        let aura = scene.auraNodes.isEmpty ? 0 : min(nodeCount * 80, maxParticles - riders)
        let scaledRiders = Int(Float(riders) * particleScale)
        let scaledAura = Int(Float(aura) * particleScale)
        let active = nodeCount == 0 ? 0 : scaledRiders + scaledAura
        return (nodeCount, edgeCount, active, scaledRiders)
    }
}
