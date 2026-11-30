import Metal
import SceneKit
import UIKit
import simd

/// A rede do Elo dentro da floresta: o chão de grama onde ela é desenhada, a câmera olhando a
/// árvore de cima (presa à câmera da rede) e a árvore transparente no foco.
final class EloNetworkStage: NSObject {
    private static let groundWidth: CGFloat = 2400
    /// Diâmetro da copa em unidades da rede.
    private static let treeSize: Float = 108
    // Brilho e partículas são amostrados linearmente pelo chão. Os rostos ficam no SwiftUI.
    private static let maximumEffectScale: CGFloat = 1.5

    /// Desenha a textura da rede na thread de desenho do SceneKit.
    let drawer = EloNetworkDrawer()

    private let scene: SCNScene
    private weak var view: SCNView?
    private let pivot: SCNNode
    private let cameraNode: SCNNode
    private var ground: SCNNode?
    private var light: SCNNode?
    private var lightMaterials: [SCNMaterial] = []
    private(set) var network: MemoryScene?
    private var request = 0
    private var link: CADisplayLink?
    private var playback = true
    /// Quadros por segundo: 30 com algo mudando, 20 com a rede parada.
    private var frameRate = 30
    private var lastView: (cam: SIMD2<Float>, zoom: Float)?
    private var stillSince: CFTimeInterval = 0

    private var tree: SCNNode?
    private var treeRadius: Float = 4
    private var treeTop: Float = 8
    private var center = SIMD3<Float>.zero
    private var syncOn = false
    private var syncReady = false
    private var anchor = SIMD2<Float>.zero
    private var distance: Float = 60
    private var lastSync = CACurrentMediaTime()
    private var ghost: [(SCNMaterial, SCNBlendMode, CGFloat, Bool)] = []
    private var treeAlpha: Float = 1
    private var saved: (zNear: Double, zFar: Double, fogStart: CGFloat, fogEnd: CGFloat)?

    init(scene: SCNScene, view: SCNView, pivot: SCNNode, cameraNode: SCNNode) {
        self.scene = scene
        self.view = view
        self.pivot = pivot
        self.cameraNode = cameraNode
        super.init()
    }

    // MARK: Entrar e sair

    /// `network` novo com a mesma árvore: só troca o desenho.
    func show(_ network: MemoryScene, tree: SCNNode, at position: SIMD2<Float>, radius: Float, top: Float,
              yaw: Float, animated: Bool) {
        if network !== self.network { attach(network) }
        guard tree !== self.tree else { return }
        restoreTree()
        self.tree = tree
        treeRadius = radius
        treeTop = top
        center = SIMD3(position.x, 0, position.y)
        prepareMaterials()
        ground?.position = SCNVector3(position.x, -0.025, position.y)
        light?.position = SCNVector3(position.x, 0.03, position.y)
        ground?.isHidden = false
        light?.isHidden = false
        setNight(1)

        if saved == nil, let camera = cameraNode.camera {
            saved = (camera.zNear, camera.zFar, scene.fogStartDistance, scene.fogEndDistance)
        }
        cameraNode.camera?.zNear = 1
        cameraNode.camera?.zFar = 2000
        scene.fogStartDistance = 2000
        scene.fogEndDistance = 3500

        // a câmera sobe e olha a árvore de cima, de longe
        distance = treeDistance(zoom: 0.45)
        syncOn = false
        syncReady = false
        startLink()
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 1.6 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        SCNTransaction.completionBlock = { [weak self] in
            DispatchQueue.main.async { if self?.tree != nil { self?.syncOn = true } }
        }
        pivot.simdPosition = center
        pivot.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -.pi / 2 + 0.002, axis: SIMD3(1, 0, 0))
        cameraNode.position = SCNVector3(0, 0, distance)
        SCNTransaction.commit()
    }

    func hide() {
        guard tree != nil else { return }
        attach(nil)
        restoreTree()
        tree = nil
        syncOn = false
        link?.invalidate()
        link = nil
        setFrameRate(30)
        lastView = nil
        setNight(0)
        ground?.isHidden = true
        light?.isHidden = true
        if let saved {
            cameraNode.camera?.zNear = saved.zNear
            cameraNode.camera?.zFar = saved.zFar
            scene.fogStartDistance = saved.fogStart
            scene.fogEndDistance = saved.fogEnd
        }
        saved = nil
    }

    private func attach(_ next: MemoryScene?) {
        network = next
        request &+= 1
        let current = request
        drawer.setRenderer(nil)
        guard let device = view?.device else { return }
        guard let next else {
            drawer.clear(device: device)
            return
        }
        EloMetalWarmup.shared.prepareRenderer(device: device, scene: next) { [weak self] renderer in
            guard let self, self.request == current else { return }
            self.drawer.setRenderer(renderer)
        }
    }

    // MARK: Chão e luz

    /// A rede é desenhada fora da tela, nas coordenadas da tela; o chão e a grama leem essa
    /// textura e acendem o que estiver embaixo dela.
    private func prepareMaterials() {
        guard let view, let device = view.device, view.bounds.width > 1 else { return }
        if ground == nil { buildGround() }
        let scale = min(view.contentScaleFactor, Self.maximumEffectScale)
        drawer.prepare(device: device, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale))
        guard let textures = drawer.textures else { return }

        var materials = light?.geometry?.materials ?? []
        if let grass = scene.rootNode.childNode(withName: "grass", recursively: false)?
            .childNodes.first?.geometry?.firstMaterial {
            materials.append(grass)
        }
        let net = SCNMaterialProperty(contents: textures.net)
        let trail = SCNMaterialProperty(contents: textures.trail)
        for material in materials {
            if !lightMaterials.contains(where: { $0 === material }) {
                var modifiers = material.shaderModifiers ?? [:]
                modifiers[.fragment] = Self.shader
                material.shaderModifiers = modifiers
                lightMaterials.append(material)
            }
            material.setValue(net, forKey: "rmNet")
            material.setValue(trail, forKey: "rmTrail")
        }
    }

    private func setNight(_ value: Float) {
        for material in lightMaterials { material.setValue(NSNumber(value: value), forKey: "rmNight") }
    }

    private func buildGround() {
        let width = Self.groundWidth
        let grass = SCNMaterial()
        grass.lightingModel = .lambert
        grass.diffuse.contents = ForestCoordinator.grassTexture
        grass.diffuse.wrapS = .repeat
        grass.diffuse.wrapT = .repeat
        let detail = Float(width * 190 / (320 * 14))
        grass.diffuse.contentsTransform = SCNMatrix4MakeScale(detail, detail, 1)
        grass.diffuse.mipFilter = .linear
        grass.multiply.contents = ForestCoordinator.patchTexture
        grass.multiply.wrapS = .repeat
        grass.multiply.wrapT = .repeat
        let patches = Float(width * 7 / 320)
        grass.multiply.contentsTransform = SCNMatrix4MakeScale(patches, patches, 1)

        let glow = SCNMaterial()
        glow.lightingModel = .constant
        glow.diffuse.contents = UIColor.black
        glow.blendMode = .add
        glow.writesToDepthBuffer = false
        glow.isDoubleSided = true

        func plane(_ material: SCNMaterial) -> SCNNode {
            let geometry = SCNPlane(width: width, height: width)
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.eulerAngles.x = -.pi / 2
            node.name = "ground"
            node.isHidden = true
            node.castsShadow = false
            scene.rootNode.addChildNode(node)
            return node
        }
        ground = plane(grass)
        light = plane(glow)
    }

    private static let shader = """
    #pragma arguments
    float rmNight;
    texture2d<float> rmNet;
    texture2d<float> rmTrail;
    #pragma body
    if (rmNight > 0.001) {
        constexpr sampler smp(filter::linear, address::clamp_to_zero);
        float4 clip = scn_frame.projectionTransform * float4(_surface.position, 1.0);
        float2 uv = float2(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5);
        float3 net = rmNet.sample(smp, uv).rgb;
        float3 trail = rmTrail.sample(smp, uv).rgb;
        float L = dot(trail, float3(0.3, 0.6, 0.1));
        float3 lightCol = float3(0.78, 1.0, 0.82) * L;
        float3 albedo = _surface.diffuse.rgb;
        _output.color.rgb += (net * 0.75 + albedo * lightCol * 2.2) * rmNight;
    }
    """

    // MARK: Quadro a quadro

    func setPlayback(_ playing: Bool) {
        guard playback != playing else { return }
        playback = playing
        link?.isPaused = !playing
        if playing { lastSync = CACurrentMediaTime() }
    }

    private func startLink() {
        guard link == nil else { return }
        let next = CADisplayLink(target: self, selector: #selector(tick))
        // no mesmo ritmo em que a floresta é desenhada; acima disso o trabalho era descartado
        next.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        next.isPaused = !playback
        next.add(to: .main, forMode: .common)
        link = next
    }

    private func setFrameRate(_ rate: Int) {
        guard rate != frameRate else { return }
        frameRate = rate
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate),
                                                         preferred: Float(rate))
        view?.preferredFramesPerSecond = rate
    }

    private func treeDistance(zoom: Float) -> Float {
        guard let view else { return distance }
        let fov = Float(cameraNode.camera?.fieldOfView ?? 50) * .pi / 180
        let focal = Float(view.bounds.height) * 0.5 / tan(fov * 0.5)
        // de longe a árvore também encolhe, para não tampar o miolo das linhas
        let onScreen = max(Self.treeSize * zoom, network?.compact == true ? 28 : 62)
        return min(max(2 * treeRadius * focal / onScreen + treeTop * 0.85, 12), 900)
    }

    /// Avança a rede e prende a câmera da floresta à dela: arrastar ou ampliar a rede move a árvore junto.
    @objc private func tick() {
        guard let view, let network else { return }
        drawer.step(viewSize: SIMD2(Float(view.bounds.width), Float(view.bounds.height)),
                    pixelScale: Float(min(view.contentScaleFactor, Self.maximumEffectScale)))
        applyTreeAlpha(network.treeAlpha)
        fadeCompanions(network.treeAlpha)

        // a camada de bolinhas e fotos só é avisada quando o desenho dela muda
        network.updateCompact()
        let stamp = network.drawStamp
        if network.redraw.stamp != stamp { network.redraw.stamp = stamp }

        // parada e sem gesto por meio segundo: menos quadros (as partículas são lentas)
        let clock = CACurrentMediaTime()
        let moved = lastView.map {
            simd_distance_squared($0.cam, network.cam) * network.zoom * network.zoom > 0.25 * 0.25 ||
                abs($0.zoom - network.zoom) > 0.0005
        } ?? true
        lastView = (network.cam, network.zoom)
        if moved || !network.isResting { stillSince = clock }
        setFrameRate(clock - stillSince > 0.5 ? 20 : 30)
        guard syncOn, network.zoom > 0.01 else { return }
        if !syncReady {
            anchor = network.hasCore && !network.nodes.isEmpty ? network.nodes[0].pos : network.cam
            distance = Float(cameraNode.position.z)
            lastSync = CACurrentMediaTime()
            syncReady = true
            return
        }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastSync, 0.1))
        lastSync = now
        distance += (treeDistance(zoom: network.zoom) - distance) * (1 - exp(-dt * 8))
        let offset = (anchor - network.cam) * network.zoom
        let fov = Float(cameraNode.camera?.fieldOfView ?? 50) * .pi / 180
        let focal = Float(view.bounds.height) * 0.5 / tan(fov * 0.5)
        var right = cameraNode.simdWorldRight; right.y = 0
        var up = cameraNode.simdWorldUp; up.y = 0
        guard simd_length(right) > 0.01, simd_length(up) > 0.01 else { return }
        let move = (simd_normalize(right) * offset.x - simd_normalize(up) * offset.y) * (distance / focal)
        let position = center - move
        if pivot.simdPosition != position { pivot.simdPosition = position }
        if abs(cameraNode.simdPosition.z - distance) > 0.002 { cameraNode.position = SCNVector3(0, 0, distance) }
    }

    // MARK: Árvore transparente no foco

    /// Os vagalumes em volta da árvore: somem por inteiro enquanto ela fica transparente (fotos à mostra)
    /// e voltam com ela.
    var companions: SCNNode?

    private func fadeCompanions(_ treeAlpha: Float) {
        guard let companions else { return }
        let fade = CGFloat(min(max((treeAlpha - Self.focusedTreeAlpha) / (1 - Self.focusedTreeAlpha), 0), 1))
        if abs(companions.opacity - fade) > 0.002 { companions.opacity = fade }
    }

    /// A transparência da árvore com as fotos à mostra (`FocusController.setFocus`).
    private static let focusedTreeAlpha: Float = 0.22

    private func applyTreeAlpha(_ alpha: Float) {
        guard abs(alpha - treeAlpha) > 0.002 else { return }
        guard alpha < 0.999 else { restoreTree(); return }
        treeAlpha = alpha
        if ghost.isEmpty, let tree {
            var seen = Set<ObjectIdentifier>()
            tree.enumerateHierarchy { node, _ in
                guard node.name != "ring", node.name != "label" else { return }
                for material in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(material)).inserted {
                    ghost.append((material, material.blendMode, material.transparency, material.writesToDepthBuffer))
                    material.blendMode = .alpha
                    material.writesToDepthBuffer = false
                }
            }
        }
        for (material, _, _, _) in ghost { material.transparency = CGFloat(alpha) }
    }

    private func restoreTree() {
        for (material, blend, alpha, depth) in ghost {
            material.blendMode = blend
            material.transparency = alpha
            material.writesToDepthBuffer = depth
        }
        ghost = []
        treeAlpha = 1
    }
}

/// O que as duas threads dividem: a simulação anda na principal, o desenho na do SceneKit.
nonisolated final class EloNetworkDrawer: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var renderer: EloFlowRenderer?
    private var net: MTLTexture?
    private var trail: MTLTexture?
    private var frameCallback: (remaining: Int, done: @Sendable () -> Void)?

    func afterFrames(_ count: Int, done: @escaping @Sendable () -> Void) {
        lock.withLock { frameCallback = (count, done) }
    }

    func clearFrameCallback() {
        lock.withLock { frameCallback = nil }
    }

    var textures: (net: MTLTexture, trail: MTLTexture)? {
        lock.withLock { net.flatMap { n in trail.map { (n, $0) } } }
    }

    func setRenderer(_ next: EloFlowRenderer?) { lock.withLock { renderer = next } }

    func step(viewSize: SIMD2<Float>, pixelScale: Float) {
        let current = lock.withLock { renderer }
        current?.step(viewSize: viewSize, pixelScale: pixelScale, particleScale: 1)
    }

    func prepare(device: MTLDevice, width: Int, height: Int) {
        if let net = lock.withLock({ net }), net.width == width, net.height == height { return }
        func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(w, 1),
                                                             height: max(h, 1), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let n = texture(width, height, EloFlowPipelines.screenFormat),
              let t = texture(width / 3, height / 3, EloFlowPipelines.hdrFormat) else { return }
        // Textura nova vem com lixo da memória (aparecia como um clarão roxo ao abrir a rede):
        // só fica visível para o chão depois de apagada de verdade.
        wipe([n, t], device: device)
        lock.withLock { net = n; trail = t }
    }

    /// Apaga a luz da rede, para o último quadro não ficar preso no chão.
    func clear(device: MTLDevice) {
        guard let textures else { return }
        wipe([textures.net, textures.trail], device: device)
    }

    private var wipeQueue: MTLCommandQueue?

    /// Pinta as texturas de transparente e espera a GPU terminar (são duas passadas vazias, instantâneas),
    /// para o SceneKit nunca ler uma textura antes de ela estar limpa.
    private func wipe(_ textures: [MTLTexture], device: MTLDevice) {
        if wipeQueue == nil { wipeQueue = device.makeCommandQueue() }
        guard let commands = wipeQueue?.makeCommandBuffer() else { return }
        for texture in textures {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            commands.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
    }

    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let ready = lock.withLock { () -> (@Sendable () -> Void)? in
            guard let callback = frameCallback else { return nil }
            if callback.remaining > 1 {
                frameCallback?.remaining -= 1
                return nil
            }
            frameCallback = nil
            return callback.done
        }
        ready?()
    }

    func renderer(_ renderer: SCNSceneRenderer, willRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let (flow, out, light) = lock.withLock { (self.renderer, net, trail) }
        guard let flow, let queue = renderer.commandQueue, let out, let light else { return }
        flow.encode(queue: queue, output: out, trail: light)
    }
}
