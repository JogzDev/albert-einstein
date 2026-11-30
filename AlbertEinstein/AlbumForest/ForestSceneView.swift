import SceneKit
import SwiftData
import SwiftUI

struct ForestPhotoReference: Identifiable, Hashable {
    var id: String { photoID }
    let albumID: PersistentIdentifier
    let photoID: String
}

struct ForestDrop: Equatable {
    struct Card {
        let ref: ForestPhotoReference
        let image: UIImage
    }

    let id = UUID()
    let treeID: PersistentIdentifier
    let photos: [Card]

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

enum TreeShape: String, CaseIterable, Identifiable {
    case round, pine, cypress, baobab, willow, acacia

    var id: String { rawValue }

    var name: String {
        switch self {
        case .round: "Redonda"
        case .pine: "Pinheiro"
        case .cypress: "Cipreste"
        case .baobab: "Baobá"
        case .willow: "Chorão"
        case .acacia: "Acácia"
        }
    }

    /// O formato e a cor de uma árvore: os escolhidos ou, em árvores antigas, os da espécie.
    static func look(of tree: Tree) -> (colorHex: UInt32, shape: TreeShape) {
        let fallback: (colorHex: UInt32, shape: TreeShape) = switch TreeSpecies(rawValue: tree.species) ?? .ipe {
        case .ipe: (0xCE917C, .round)
        case .araucaria: (0x89C77E, .pine)
        case .figueira: (0xA4C673, .baobab)
        case .palmeira: (0x7FB79B, .willow)
        }
        return (tree.colorHex.map { UInt32(truncatingIfNeeded: $0) } ?? fallback.colorHex,
                tree.shape.flatMap(TreeShape.init(rawValue:)) ?? fallback.shape)
    }
}

struct ForestTreeInfo: Equatable {
    let id: PersistentIdentifier
    let seed: UInt64
    let name: String
    let colorHex: UInt32
    let shape: TreeShape
    let x: Float
    let z: Float

    init(tree: Tree, index: Int) {
        id = tree.persistentModelID
        seed = tree.createdAt.timeIntervalSinceReferenceDate.bitPattern
        name = tree.name
        (colorHex, shape) = TreeShape.look(of: tree)
        let angle = Float(index - 1) * 2.399963 + 0.4
        let radius: Float = index == 0 ? 0 : min(24, 9 + 3.1 * sqrt(Float(index - 1)))
        x = cos(angle) * radius
        z = sin(angle) * radius
    }
}

struct ForestFrameRequest: Equatable {
    let id = UUID()
    var waitsForSelectedTree = false
}

/// The designers' SceneKit forest. Its camera tracks the SwiftUI network's hub when an album is open.
struct ForestSceneView: UIViewRepresentable {
    let trees: [ForestTreeInfo]
    let selectedID: PersistentIdentifier?
    let drop: ForestDrop?
    let nightID: PersistentIdentifier?
    let hubInWindow: CGPoint
    var hubDiameter: CGFloat = 63
    let isInFocus: Bool
    /// Rede aberta, desenhada no chão em volta da árvore (como no Elo).
    var network: MemoryScene? = nil
    /// Hora do dia e tempo da floresta.
    var light: ForestLight = .day
    var weather: ForestWeather? = nil
    let animates: Bool
    let onSelect: (PersistentIdentifier?) -> Void
    let onOpenPhoto: (ForestPhotoReference) -> Void
    var frameRequest: ForestFrameRequest? = nil
    var onFrameReady: @MainActor @Sendable (UUID) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.forestInstant) private var instant
    @Environment(\.forestInsets) private var insets

    func makeCoordinator() -> ForestCoordinator { ForestCoordinator() }

    func makeUIView(context: Context) -> SCNView { context.coordinator.makeView() }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        // instantâneo: câmera e luz pulam direto (ensaio escondido da rede na abertura do app)
        coordinator.reduceMotion = reduceMotion || instant
        coordinator.setInsets(insets)
        coordinator.onSelect = onSelect
        coordinator.onOpenPhoto = onOpenPhoto
        // a rede é desenhada quadro a quadro: com ela aberta a cena não pode parar
        let playback = animates && (!reduceMotion || network != nil || frameRequest != nil)
        if view.isPlaying != playback { view.isPlaying = playback }
        if view.rendersContinuously != playback { view.rendersContinuously = playback }
        coordinator.setPlayback(playback)
        coordinator.sync(trees)
        coordinator.setEnvironment(light: light, weather: weather)
        coordinator.focus(selectedID)
        coordinator.setNight(nightID, anchor: hubInWindow, diameter: hubDiameter, inFocus: isInFocus, network: network)
        if let drop, drop.id != coordinator.lastDropID {
            coordinator.lastDropID = drop.id
            coordinator.drop(drop)
        }
        coordinator.waitForFrames(frameRequest, selectedID: selectedID, onReady: onFrameReady)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: ForestCoordinator) {
        view.isPlaying = false
        view.rendersContinuously = false
        coordinator.stopRendering()
    }
}

final class ForestCoordinator: NSObject {
    private struct Entry {
        let info: ForestTreeInfo
        let node: SCNNode
        let canopy: SCNNode
        let top: Float
        let radius: Float
        let windMaterials: [SCNMaterial]
        /// Todos os materiais da árvore, com a janela de visão (`SeeThrough`).
        let materials: [SCNMaterial]
    }

    var onSelect: (PersistentIdentifier?) -> Void = { _ in }
    var onOpenPhoto: (ForestPhotoReference) -> Void = { _ in }
    var lastDropID: UUID?
    var reduceMotion = false

    private let scene = SCNScene()
    private let pivot = SCNNode()
    private let cameraNode = SCNNode()
    private let treeLight = SCNNode()
    private let ambient = SCNNode()
    private let sun = SCNNode()
    private weak var view: SCNView?
    private var trees: [PersistentIdentifier: Entry] = [:]
    private var fallen: [SCNNode] = []
    private var fallenRefs: [String: ForestPhotoReference] = [:]
    private var fallenCounter = 0
    private var nightID: PersistentIdentifier?
    private var nightAnchor: CGPoint?
    private var nightSize: CGSize = .zero
    private var nightDiameter: CGFloat = 0
    private var focused: PersistentIdentifier?
    private var didFocus = false
    private var initialized = false
    private var ghostMats: [(SCNMaterial, SCNBlendMode, CGFloat, Bool)] = []
    private var stage: EloNetworkStage?
    private var frameRequestID: UUID?
    private var networkLit = false

    private struct Environment: Equatable {
        let light: ForestLight
        let weather: ForestWeather?
    }
    private var environment: Environment?
    private var dayAmbient: CGFloat = 420
    private var daySun: CGFloat = 1050
    private var wind: Float = 1
    private let critters = ForestCritters()
    private let nightSky = ForestScenery.nightSky()
    private var mountainMaterial: SCNMaterial?
    /// Alcança a lua e as estrelas, atrás das montanhas.
    private static let farPlane: Double = 640
    /// Borboletas e abelhas soltas: dormem à noite.
    private var dayInsects: [SCNNode] = []

    private var yaw: Float = 0.6
    private var pitch: Float = -0.45
    private var distance: Float = 26
    private var target = SCNVector3Zero
    private var pinchStart: Float = 26
    private let cameraLimit: Float = 31

    private func maxDistance() -> Float {
        let off = (target.x * target.x + target.z * target.z).squareRoot()
        return max(12, min((cameraLimit - off) / max(cos(pitch), 0.25), 60))
    }

    /// O mais perto que a câmera chega: a árvore inteira (copa e topo) e o círculo dos bichos pousados
    /// na base cabem na parte livre da tela, entre a barra de cima e o painel.
    private func closestDistance(to entry: Entry) -> Float {
        let (tanH, tanV) = lens
        let toCamera = rigRotation.inverse
        let center = SIMD3<Float>(entry.info.x, entry.top * 0.45, entry.info.z)
        let window = freeWindow
        let half = (window.hi - window.lo) / 2 - 0.05
        // o círculo dos bichos (ForestCritters) mais uma folga para as asas, a copa e o topo
        let ring = entry.radius * 0.82 + 0.3
        var points: [SIMD3<Float>] = (0..<24).map { i in
            let a = Float(i) / 24 * 2 * .pi
            return SIMD3(entry.info.x + cos(a) * ring, 0.45, entry.info.z + sin(a) * ring)
        }
        points += (0..<16).map { i in
            let a = Float(i) / 16 * 2 * .pi
            return SIMD3(entry.info.x + cos(a) * entry.radius * 0.9, entry.top * 0.78, entry.info.z + sin(a) * entry.radius * 0.9)
        }
        points.append(SIMD3(entry.info.x, entry.top + 0.3, entry.info.z))
        let local = points.map { toCamera.act($0 - center) }
        func fits(_ distance: Float) -> Bool {
            local.allSatisfy { q in
                let depth = distance - q.z
                guard depth > 1 else { return false }
                return abs(q.x / (depth * tanH)) <= half.x && abs(q.y / (depth * tanV)) <= half.y
            }
        }
        var near: Float = 4, far: Float = 120
        for _ in 0..<22 {
            let middle = (near + far) / 2
            if fits(middle) { far = middle } else { near = middle }
        }
        return far
    }

    func makeView() -> SCNView {
        let view = SCNView(frame: .zero)
        view.scene = scene
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.accessibilityElementsHidden = true
        self.view = view
        buildWorld()
        let stage = EloNetworkStage(scene: scene, view: view, pivot: pivot, cameraNode: cameraNode)
        view.delegate = stage.drawer
        self.stage = stage
        stage.companions = critters.root
        view.pointOfView = cameraNode
        applyRig(animated: false)

        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        return view
    }

    private func buildWorld() {
        let sky = Self.skyImage()
        scene.background.contents = sky
        scene.fogColor = UIColor(hex: 0x4A6E6A)
        scene.fogStartDistance = 170
        scene.fogEndDistance = 420
        scene.fogDensityExponent = 1.4

        let cam = SCNCamera()
        cam.fieldOfView = 50
        cam.zNear = 0.1
        cam.zFar = Self.farPlane
        cameraNode.camera = cam
        pivot.addChildNode(cameraNode)
        scene.rootNode.addChildNode(pivot)

        // luzes: céu de fim de tarde + sol baixo e quente
        treeLight.light = SCNLight()
        treeLight.light?.type = .omni
        treeLight.light?.intensity = 0
        treeLight.light?.color = UIColor(red: 0.85, green: 1.0, blue: 0.85, alpha: 1)
        treeLight.light?.attenuationStartDistance = 0
        treeLight.light?.attenuationFalloffExponent = 1.2
        scene.rootNode.addChildNode(treeLight)
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 420
        ambient.light?.color = UIColor(red: 0.72, green: 0.82, blue: 0.95, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1050
        sun.light?.color = UIColor(red: 1.0, green: 0.88, blue: 0.72, alpha: 1)
        // Sombra: o sol fica longe e mira o centro da floresta, e o mapa de sombra cobre a área
        // inteira. Antes ele ficava na origem, metade da cena caía atrás da luz e, no modo
        // "deferred", o iPhone escurecia a floresta toda.
        sun.light?.castsShadow = false   // desenhar a cena de novo só para a sombra custava caro
        sun.light?.shadowMode = .forward
        sun.light?.automaticallyAdjustsShadowProjection = false
        sun.light?.orthographicScale = 55
        sun.light?.zNear = 1
        sun.light?.zFar = 260
        sun.light?.shadowColor = UIColor(white: 0, alpha: 0.35)
        sun.light?.shadowRadius = 2
        sun.light?.shadowSampleCount = 4
        sun.light?.shadowBias = 2
        sun.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
        sun.position = SCNVector3(48, 80, 36)
        sun.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(sun)

        // grama
        let plane = SCNPlane(width: 320, height: 320)
        let grass = SCNMaterial()
        grass.lightingModel = .lambert
        grass.diffuse.contents = Self.grassTexture
        grass.diffuse.wrapS = .repeat
        grass.diffuse.wrapT = .repeat
        grass.diffuse.contentsTransform = SCNMatrix4MakeScale(190, 190, 1)
        grass.diffuse.mipFilter = .linear
        // manchas grandes (mais claras / mais escuras) que quebram a repetição do ladrilho
        grass.multiply.contents = Self.patchTexture
        grass.multiply.wrapS = .repeat
        grass.multiply.wrapT = .repeat
        grass.multiply.contentsTransform = SCNMatrix4MakeScale(7, 7, 1)
        plane.materials = [grass]
        let ground = SCNNode(geometry: plane)
        ground.eulerAngles.x = -.pi / 2
        ground.name = "ground"
        scene.rootNode.addChildNode(ground)

        addGrassAsync()
        scene.rootNode.addChildNode(Self.flowers())
        scene.rootNode.addChildNode(Self.bushes())
        scene.rootNode.addChildNode(critters.root)
        addInsects()
        let mountains = ForestScenery.mountains()
        mountainMaterial = mountains.geometry?.firstMaterial
        scene.rootNode.addChildNode(mountains)
        scene.rootNode.addChildNode(ForestScenery.clouds())
        nightSky.isHidden = true
        scene.rootNode.addChildNode(nightSky)
    }

    /// A grama tem dezenas de milhares de lâminas. A CONTA fica fora da thread principal (para
    /// a floresta aparecer na hora), mas os objetos do SceneKit só são criados na principal:
    /// criá-los enquanto o renderizador desenha quebra o Metal.
    private func addGrassAsync() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = GrassField.buildData()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scene.rootNode.addChildNode(GrassField.assemble(data))
            }
        }
    }

    func setPlayback(_ playing: Bool) {
        stage?.setPlayback(playing)
    }

    func waitForFrames(_ request: ForestFrameRequest?, selectedID: PersistentIdentifier?,
                       onReady: @escaping @MainActor @Sendable (UUID) -> Void) {
        guard let stage, request?.id != frameRequestID else { return }
        if request?.waitsForSelectedTree == true {
            guard let selectedID, trees[selectedID] != nil else { return }
        }
        frameRequestID = request?.id
        guard let request else {
            stage.drawer.clearFrameCallback()
            return
        }
        let id = request.id
        // Leave room for the frames already queued by the renderer when the scene changes.
        stage.drawer.afterFrames(5) {
            Task { @MainActor in onReady(id) }
        }
    }

    func stopRendering() {
        stage?.drawer.clearFrameCallback()
        stage?.hide()
    }

    func sync(_ infos: [ForestTreeInfo]) {
        let ids = Set(infos.map(\.id))
        var changed = false
        for (id, e) in trees where !ids.contains(id) {
            e.node.runAction(.sequence([.scale(to: 0.01, duration: 0.35), .removeFromParentNode()]))
            trees[id] = nil
            changed = true
        }
        for info in infos {
            if let e = trees[info.id], e.info == info { continue }
            let old = trees[info.id]
            old?.node.removeFromParentNode()
            let entry = Self.makeTree(info)
            entry.node.childNode(withName: "ring", recursively: false)?.isHidden = info.id != focused
            entry.node.childNode(withName: "label", recursively: false)?.isHidden = info.id == focused
            scene.rootNode.addChildNode(entry.node)
            if initialized, old == nil, !reduceMotion {
                entry.node.scale = SCNVector3(0.01, 0.01, 0.01)
                let grow = SCNAction.scale(to: 1, duration: 1.1)
                grow.timingMode = .easeOut
                entry.node.runAction(grow)
            }
            for material in entry.windMaterials { material.setValue(NSNumber(value: wind), forKey: "windStrength") }
            trees[info.id] = entry
            changed = true
        }
        initialized = true
        if changed, networkLit { hideOtherTrees() }     // árvore nova ou refeita com a rede aberta
        if changed {
            seeThroughFocus = nil       // árvore nova ou refeita: a janela é reaplicada a todas
            updateOcclusion()
            gatherCritters()
        }      // a árvore em foco pode ter mudado de formato ou sumido
        if changed, didFocus, focused == nil, nightID == nil {
            overview()
            applyRig(animated: true)
        }
    }

    /// Céu, névoa, sol (ou lua) e vento conforme a hora e o tempo, como no Elo.
    func setEnvironment(light: ForestLight, weather: ForestWeather?) {
        let next = Environment(light: light, weather: weather)
        guard next != environment else { return }
        environment = next

        let cloud = min(1, max(0, weather?.effectiveCloud ?? 0))
        let day = light.daylight, twilight = light.twilight
        let dawn = light.phase == .dawn, night = light.phase == .night

        scene.background.contents = Self.skyImage(light: light, cloud: cloud)
        scene.fogColor = UIColor(hex: 0x172E72)
            .mixed(with: UIColor(hex: 0xE4F4DB), day)
            .mixed(with: UIColor(hex: dawn ? 0xE6A7AA : 0xF29B68), twilight * 0.78)
            .mixed(with: UIColor(hex: 0x65717C), cloud * 0.44)
        scene.fogStartDistance = CGFloat(900 - day * 780 - cloud * (770 - day * 62.5))
        scene.fogEndDistance = CGFloat(1400 - day * 1070 - cloud * (1110 - day * 950))

        // de noite a luz é a da lua: azulada e mais fraca
        let dim = night ? 0.55 : 1
        dayAmbient = CGFloat((380 + day * 40 + twilight * 25) * (1 - cloud * 0.14) * dim)
        daySun = CGFloat((1100 - day * 50 - twilight * 215) * (1 - cloud * 0.58) * dim)
        ambient.light?.color = night ? UIColor(hex: 0xC2D3F2) : UIColor(hex: 0x8CADFF)
            .mixed(with: UIColor(hex: 0xB8D1F2), day)
            .mixed(with: UIColor(hex: dawn ? 0xBEA9DC : 0xC7A1C7), twilight * 0.65)
        sun.light?.color = night ? UIColor(hex: 0xD6E2FF) : UIColor(hex: 0xB8D1FF)
            .mixed(with: UIColor(hex: 0xFFE0B8), day)
            .mixed(with: UIColor(hex: dawn ? 0xFFCAA8 : 0xFF9970), twilight)
            .mixed(with: UIColor(hex: 0xC5CFDB), cloud * 0.62)
        sun.position = SCNVector3(Float(48 - (dawn ? 96 * twilight : 0)), Float(22 + 58 * (1 - twilight)), 36)
        sun.look(at: SCNVector3Zero)
        if nightID == nil {
            ambient.light?.intensity = dayAmbient
            sun.light?.intensity = daySun
        }

        critters.setNight(night)
        nightSky.isHidden = !night
        // as montanhas têm a luz pintada: escurecem (azuladas) à noite, esquentam no fim do dia
        mountainMaterial?.multiply.contents = UIColor(hex: 0x34506A)
            .mixed(with: .white, day)
            .mixed(with: UIColor(hex: dawn ? 0xF5D9BE : 0xF0C090), twilight * 0.5)
            .mixed(with: UIColor(hex: 0x8C96A2), cloud * 0.45)
        for insect in dayInsects { insect.isHidden = night }

        wind = weather.map { Float($0.windStrength) } ?? 1
        for material in trees.values.flatMap(\.windMaterials) {
            material.setValue(NSNumber(value: wind), forKey: "windStrength")
        }
    }

    private static func skyImage(light: ForestLight, cloud: Double) -> UIImage {
        let day: [UInt32] = [0x2E86DE, 0x5BB0F0, 0xBFE4F8, 0x9CCB8F]
        let night: [UInt32] = [0x070F2E, 0x0E1D52, 0x1D3A82, 0x172E72]
        let twilight: [UInt32] = light.phase == .dawn
            ? [0x294C94, 0x897EBD, 0xFFC0A7, 0xF5D7AC]
            : [0x303A82, 0xAE648F, 0xFFA162, 0xF3BE8C]
        let overcast: [UInt32] = [0x414F63, 0x667484, 0x9BA9B4, 0x899C96]
        let colors = day.indices.map { index in
            UIColor(hex: night[index])
                .mixed(with: UIColor(hex: day[index]), light.daylight)
                .mixed(with: UIColor(hex: twilight[index]), light.twilight * 0.92)
                .mixed(with: UIColor(hex: overcast[index]), cloud * (0.22 + 0.53 * light.daylight))
                .cgColor
        }
        let size = CGSize(width: 8, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                      locations: [0, 0.45, 0.72, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }

    func focus(_ id: PersistentIdentifier?) {
        guard !didFocus || id != focused else { return }
        focused = id
        didFocus = true
        gatherCritters()
        guard nightID == nil else { return }
        clearFallen()
        prepareDayPose()
        applyRig(animated: true)
    }

    private func gatherCritters() {
        critters.calm = reduceMotion
        critters.gather(at: focused.flatMap { trees[$0] }.map {
            ForestCritters.Perch(center: SIMD3($0.info.x, 0, $0.info.z), radius: $0.radius)
        })
    }

    private func prepareDayPose() {
        for (id, entry) in trees {
            entry.node.childNode(withName: "ring", recursively: false)?.isHidden = id != focused
            entry.node.childNode(withName: "label", recursively: false)?.isHidden = id == focused
        }
        if let focused, let entry = trees[focused] {
            // mira no meio da altura da árvore; a distância enquadra copa, tronco e os bichos da base
            target = SCNVector3(entry.info.x, entry.top * 0.45, entry.info.z)
            pitch = -0.32
            distance = max(closestDistance(to: entry), 8)
        } else {
            overview()
        }
    }

    func setNight(_ id: PersistentIdentifier?, anchor: CGPoint, diameter: CGFloat, inFocus: Bool,
                  network: MemoryScene? = nil) {
        if let id, let network, let entry = trees[id], let view, !view.bounds.isEmpty {
            if nightID != id || !networkLit {
                networkLit = true
                restoreTreeMaterials()
                clearFallen()
                nightID = id
                updateOcclusion()
                entry.node.childNode(withName: "ring", recursively: false)?.isHidden = true
                entry.node.childNode(withName: "label", recursively: false)?.isHidden = true
                setLighting(around: entry, network: true)
            }
            hideOtherTrees()
            // vistos de cima, pousam por fora da copa e um pouco maiores, para não sumirem
            critters.calm = reduceMotion
            critters.gather(at: .init(center: SIMD3(entry.info.x, 0, entry.info.z), radius: entry.radius * 1.8),
                            size: 2.6)
            stage?.show(network, tree: entry.node, at: SIMD2(entry.info.x, entry.info.z), radius: entry.radius,
                        top: entry.top, yaw: yaw, animated: !reduceMotion)
            return
        }
        if id == nil {
            if networkLit { gatherCritters() }
            networkLit = false
            stage?.hide()
        }
        let changed = nightID != id
        if changed {
            restoreTreeMaterials()
            nightID = id
            nightAnchor = nil
        }
        guard let id, let entry = trees[id] else {
            guard changed else { return }
            prepareDayPose()
            setLighting(around: nil)
            applyRig(animated: true)
            return
        }
        if changed {
            clearFallen()
            entry.node.childNode(withName: "ring", recursively: false)?.isHidden = true
            entry.node.childNode(withName: "label", recursively: false)?.isHidden = true
            setLighting(around: entry)
        }
        if inFocus { dim(entry) } else { restoreTreeMaterials() }
        guard let view, !view.bounds.isEmpty else { return }
        if nightAnchor != anchor || view.bounds.size != nightSize || nightDiameter != diameter {
            nightAnchor = anchor
            nightSize = view.bounds.size
            nightDiameter = diameter
            positionAbove(entry, at: view.convert(anchor, from: nil), diameter: diameter, animated: changed)
        }
    }

    private func positionAbove(_ entry: Entry, at anchor: CGPoint, diameter: CGFloat, animated: Bool) {
        guard let view else { return }
        let height = Float(view.bounds.height)
        let fov = Float(cameraNode.camera?.fieldOfView ?? 50) * .pi / 180
        let screenScale = height / (2 * tan(fov / 2))
        let sight = max(12, 2 * entry.radius * screenScale / Float(diameter))
        let canopyHeight = entry.top * 0.68
        let orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
        let right = orientation.act(SIMD3<Float>(1, 0, 0))
        let up = orientation.act(SIMD3<Float>(0, 1, 0))
        let offset = right * Float(anchor.x - view.bounds.midX) + up * Float(view.bounds.midY - anchor.y)
        let canopy = SIMD3(entry.info.x, canopyHeight, entry.info.z)
        let aim = canopy - offset * (sight / screenScale)

        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated && !reduceMotion ? 1.1 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        cameraNode.camera?.zFar = 900
        pivot.simdPosition = aim
        pivot.simdOrientation = orientation
        cameraNode.position = SCNVector3(0, 0, sight)
        SCNTransaction.commit()
    }

    /// Com uma rede aberta, só a árvore dela aparece. Garante isso a cada atualização: uma árvore
    /// refeita, ou uma animação de luz interrompida, não pode deixar outra à vista.
    private func hideOtherTrees() {
        guard networkLit, let nightID else { return }
        for (id, entry) in trees where id != nightID && entry.node.opacity != 0 {
            entry.node.opacity = 0
        }
    }

    private func setLighting(around entry: Entry?, network: Bool = false) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = reduceMotion ? 0 : 0.85
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let isNight = entry != nil
        // com a rede, a clareira fica clara o bastante para ler o gramado entre os ramos
        // na rede, o chão bem escuro dá contraste às linhas (a luz delas no chão não depende disto)
        ambient.light?.intensity = isNight ? (network ? 160 : 27) : dayAmbient
        sun.light?.intensity = isNight ? (network ? 180 : 0) : daySun
        treeLight.light?.intensity = isNight ? (network ? 320 : 1_360) : 0
        if let entry {
            treeLight.position = SCNVector3(entry.info.x + entry.radius * 0.35, entry.top + 3.5, entry.info.z)
            treeLight.light?.attenuationEndDistance = CGFloat(entry.radius * 1.5 + 3.5)
        }
        for node in scene.rootNode.childNodes where node.light == nil && node !== pivot {
            // na rede os bichos pousados continuam à vista
            if node.name == "ground" { continue }
            if node.name == "grass" {
                // vista de cima, a rede fica sobre o chão chapado; as lâminas 3D só pesavam
                node.isHidden = network
                continue
            }
            if network && node === critters.root {
                node.opacity = 1          // pode ter sido escondido antes de a rede ficar pronta
                continue
            }
            node.opacity = !isNight || node === entry?.node ? 1 : 0
        }
        SCNTransaction.commit()
    }

    private func dim(_ entry: Entry) {
        guard ghostMats.isEmpty else { return }
        var seen = Set<ObjectIdentifier>()
        entry.node.enumerateHierarchy { node, _ in
            guard node.name != "ring", node.name != "label" else { return }
            for material in node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(material)).inserted {
                ghostMats.append((material, material.blendMode, material.transparency, material.writesToDepthBuffer))
                material.blendMode = .alpha
                material.writesToDepthBuffer = false
            }
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = reduceMotion ? 0 : 0.2
        for (material, _, _, _) in ghostMats { material.transparency = 0.32 }
        SCNTransaction.commit()
    }

    private func restoreTreeMaterials() {
        for (material, blend, alpha, depth) in ghostMats {
            material.blendMode = blend
            material.transparency = alpha
            material.writesToDepthBuffer = depth
        }
        ghostMats = []
    }

    private func overview() {
        guard !trees.isEmpty else {
            target = SCNVector3Zero
            distance = 22
            pitch = -0.4
            return
        }
        var cx: Float = 0, cz: Float = 0, spread: Float = 0
        for e in trees.values {
            cx += e.info.x
            cz += e.info.z
        }
        cx /= Float(trees.count)
        cz /= Float(trees.count)
        for e in trees.values {
            spread = max(spread, simd_distance(SIMD2(cx, cz), SIMD2(e.info.x, e.info.z)))
        }
        target = SCNVector3(cx, 1.5, cz)
        pitch = -0.42
        // a tela em pé é estreita: o campo de visão horizontal é bem menor que o vertical
        distance = min(max(24, spread * 4.2 + 20), maxDistance())
    }

    /// O que cobre a cena (barra, painel, coluna): a árvore em foco é enquadrada no espaço que sobra.
    private var insets = EdgeInsets()

    private var framedSize = CGSize.zero

    /// Margens ou tamanho da tela mudaram (painel, giro do celular): reenquadra a árvore em foco.
    func setInsets(_ value: EdgeInsets) {
        guard value != insets || (view?.bounds.size ?? .zero) != framedSize else { return }
        insets = value
        // no giro do celular as margens novas chegam antes de a view ter o tamanho novo:
        // reenquadra no ciclo seguinte, já com a medida certa
        DispatchQueue.main.async { [weak self] in self?.reframe() }
    }

    private func reframe() {
        guard let view, !view.bounds.isEmpty else { return }
        framedSize = view.bounds.size
        guard nightID == nil, let focused, let entry = trees[focused] else { return }
        let window = freeWindow
        guard window.hi.x - window.lo.x > 0.3, window.hi.y - window.lo.y > 0.3 else { return }
        distance = max(closestDistance(to: entry), 8)
        applyRig(animated: true)
    }

    private var rigRotation: simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
    }

    /// A parte livre da tela, em coordenadas de -1 a 1 (y para cima). Sem árvore em foco, a tela toda.
    private var freeWindow: (lo: SIMD2<Float>, hi: SIMD2<Float>) {
        guard focused != nil, nightID == nil, let view, view.bounds.width > 1, view.bounds.height > 1 else {
            return (SIMD2(-1, -1), SIMD2(1, 1))
        }
        let w = Float(view.bounds.width), h = Float(view.bounds.height)
        return (SIMD2(-1 + 2 * Float(insets.leading) / w, -1 + 2 * Float(insets.bottom) / h),
                SIMD2(1 - 2 * Float(insets.trailing) / w, 1 - 2 * Float(insets.top) / h))
    }

    private var lens: (tanH: Float, tanV: Float) {
        let size = view?.bounds.size ?? .zero
        let aspect = size.height > 0 ? Float(size.width / size.height) : 0.46
        let tanV = tan(Float(cameraNode.camera?.fieldOfView ?? 50) * .pi / 360)
        return (tanV * aspect, tanV)
    }

    /// Desloca a câmera para o alvo cair no meio da parte livre da tela.
    private var windowShift: SIMD3<Float> {
        let window = freeWindow
        let center = (window.lo + window.hi) / 2
        guard center != .zero else { return .zero }
        let (tanH, tanV) = lens
        let right = rigRotation.act(SIMD3(1, 0, 0)), up = rigRotation.act(SIMD3(0, 1, 0))
        return -(right * (center.x * distance * tanH) + up * (center.y * distance * tanV))
    }

    // MARK: Árvores na frente

    /// Árvore cuja janela de visão está aberta agora (evita reescrever os materiais a cada quadro).
    private var seeThroughFocus: PersistentIdentifier?

    /// Com uma árvore em foco, as outras ganham um "túnel" entre a câmera e ela: o que cai dentro
    /// é recortado no shader, e a árvore em foco aparece através delas. A câmera é lida no próprio
    /// shader, então girar não exige nada daqui.
    private func updateOcclusion() {
        let active = nightID == nil ? focused : nil
        guard active != seeThroughFocus else { return }
        seeThroughFocus = active
        let entry = active.flatMap { trees[$0] }
        for (id, other) in trees {
            guard let entry, id != active else {
                SeeThrough.set(other.materials, focus: .zero, radius: 0, keep: 0)
                continue
            }
            SeeThrough.set(other.materials, focus: SIMD3(entry.info.x, entry.top * 0.5, entry.info.z),
                           radius: entry.radius * 1.15 + 0.6, keep: entry.radius * 1.1 + 0.4)
        }
    }

    private func applyRig(animated: Bool) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated && !reduceMotion ? 0.85 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let shift = windowShift
        pivot.position = SCNVector3(target.x + shift.x, target.y + shift.y, target.z + shift.z)
        pivot.eulerAngles = SCNVector3(pitch, yaw, 0)
        cameraNode.position = SCNVector3(0, 0, distance)
        SCNTransaction.commit()
        updateOcclusion()
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        guard nightID == nil else { return }
        guard let view = g.view as? SCNView else { return }
        let hits = view.hitTest(g.location(in: view), options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true,
        ])
        // fotos na grama têm prioridade
        for h in hits {
            if let name = Self.taggedAncestor(h.node, prefix: "photo:")?.name, let ref = fallenRefs[name] {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenPhoto(ref)
                return
            }
        }

        for hit in hits {
            guard let root = Self.taggedAncestor(hit.node, prefix: "memory-tree"),
                  let entry = trees.values.first(where: { $0.node === root }) else { continue }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelect(entry.info.id)
            return
        }
        if focused != nil { onSelect(nil) }
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        guard nightID == nil else { return }
        if g.state == .ended { CoachTips.shared.complete(.rotateForest) }
        let t = g.translation(in: g.view)
        g.setTranslation(.zero, in: g.view)
        yaw -= Float(t.x) * 0.008
        pitch = min(max(pitch - Float(t.y) * 0.005, -1.15), -0.08)
        // deitar a câmera a empurra para trás no chão: encolhe o afastamento se precisar
        if let entry = focused.flatMap({ trees[$0] }) {
            distance = max(distance, closestDistance(to: entry) * 0.55)     // girar não pode encostar na árvore
        } else {
            distance = min(distance, maxDistance())
        }
        applyRig(animated: false)
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        guard nightID == nil else { return }
        if g.state == .ended { CoachTips.shared.complete(.zoomForest) }
        if g.state == .began { pinchStart = distance }
        let entry = focused.flatMap { trees[$0] }
        // em foco dá para chegar mais perto que o enquadramento inteiro, e afastar um pouco além dele
        let fit = entry.map { closestDistance(to: $0) }
        let lo: Float = fit.map { $0 * 0.55 } ?? 18
        let hi: Float = fit.map { max($0 * 1.6, 26) } ?? max(lo, maxDistance())
        distance = min(max(pinchStart / Float(max(g.scale, 0.05)), lo), hi)
        applyRig(animated: false)
    }

    private static func taggedAncestor(_ node: SCNNode, prefix: String) -> SCNNode? {
        var n: SCNNode? = node
        while let cur = n {
            if cur.name?.hasPrefix(prefix) == true { return cur }
            n = cur.parent
        }
        return nil
    }

    func drop(_ req: ForestDrop) {
        guard let e = trees[req.treeID] else { return }
        clearFallen()

        // a copa sacode
        let shake = SCNAction.sequence([
            .rotateBy(x: 0.06, y: 0, z: -0.09, duration: 0.08),
            .rotateBy(x: -0.12, y: 0, z: 0.17, duration: 0.12),
            .rotateBy(x: 0.1, y: 0, z: -0.13, duration: 0.12),
            .rotateBy(x: -0.04, y: 0, z: 0.05, duration: 0.14),
        ])
        if !reduceMotion { e.canopy.runAction(shake) }
        // rajada: as folhas balançam forte e vão acalmando
        for m in e.windMaterials where !reduceMotion {
            m.setValue(NSNumber(value: 4.5), forKey: "windStrength")
        }
        let mats = e.windMaterials
        let rest = wind
        let calm = SCNAction.customAction(duration: 2.5) { _, t in
            let k = Float(t / 2.5)
            let w = 4.5 + (rest - 4.5) * (k * k * (3 - 2 * k))
            for m in mats { m.setValue(NSNumber(value: w), forKey: "windStrength") }
        }
        if !reduceMotion { e.node.runAction(calm, forKey: "gust") }

        let base = SIMD3<Float>(e.info.x, 0, e.info.z)
        // Keep fallen cards in the part of the grass visible from the focused camera.
        let towardCamera = SIMD3<Float>(sin(yaw), 0, cos(yaw))
        let acrossCamera = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let columns = 3
        for (i, photo) in req.photos.enumerated() {
            let img = photo.image
            let w: CGFloat = 1.25
            let h = w * img.size.height / max(img.size.width, 1)
            let plane = SCNPlane(width: w, height: h)
            let m = SCNMaterial()
            m.diffuse.contents = img
            m.isDoubleSided = true
            m.lightingModel = .lambert
            m.emission.contents = UIColor(white: 0.18, alpha: 1)
            plane.materials = [m]

            let node = SCNNode(geometry: plane)
            fallenCounter += 1
            let name = "photo:\(fallenCounter)"
            node.name = name
            fallenRefs[name] = photo.ref

            let a0 = Float.random(in: 0..<(2 * .pi))
            let r0 = Float.random(in: 0...(e.radius * 0.75))
            let start = base + SIMD3(cos(a0) * r0, e.top - Float.random(in: 0.6...1.6), sin(a0) * r0)
            let row = i / columns
            let countInRow = min(columns, req.photos.count - row * columns)
            let side = Float(i % columns) - Float(countInRow - 1) / 2
            let end = base + acrossCamera * (side * 1.72) + towardCamera * (3 + Float(row) * 1.65)
                + SIMD3(0, 0.75, 0)
            let landingYaw = yaw + Float.random(in: -0.18...0.18)
            let landingPitch: Float = -.pi / 2 + 0.16

            node.simdPosition = start
            node.opacity = 0
            scene.rootNode.addChildNode(node)
            fallen.append(node)

            if reduceMotion {
                node.simdPosition = end
                node.eulerAngles = SCNVector3(landingPitch, landingYaw, 0)
                node.opacity = 1
                continue
            }
            let duration = Double.random(in: 2.6...3.8)
            let phase = Float.random(in: 0...(2 * .pi))
            let spin = Float.random(in: -2.5...2.5)
            let swayDir = SIMD3<Float>(cos(phase), 0, sin(phase))

            let fall = SCNAction.customAction(duration: duration) { n, elapsed in
                let p = Float(min(elapsed / CGFloat(duration), 1))
                let s = p * p * (3 - 2 * p)
                let flutter = sin(p * .pi * 4.5 + phase) * 0.75 * (1 - p)
                var pos = start + (end - start) * SIMD3(p, pow(p, 1.25), p)
                pos += swayDir * flutter
                n.simdPosition = pos
                n.eulerAngles = SCNVector3(
                    landingPitch * s + sin(p * .pi * 5 + phase) * 0.7 * (1 - p),
                    landingYaw - spin * (1 - p),
                    sin(p * .pi * 3 + phase) * 0.9 * (1 - p))
            }
            node.runAction(.sequence([
                .wait(duration: Double(i) * 0.28 + 0.1),
                .group([.fadeIn(duration: 0.25), fall]),
            ]))
        }
    }

    private func clearFallen() {
        for node in fallen {
            node.removeAllActions()
            node.removeFromParentNode()
        }
        fallen.removeAll()
        fallenRefs.removeAll()
    }

    private static func makeTree(_ info: ForestTreeInfo) -> Entry {
        let b = TreeBuilder.build(info)
        // o recorte entra antes de a árvore ir para a cena: o SceneKit nunca troca o programa dela
        let materials = SeeThrough.attach(to: b.node)
        return Entry(info: info, node: b.node, canopy: b.canopy, top: b.top, radius: b.radius,
                     windMaterials: b.windMaterials, materials: materials)
    }

    // MARK: Cenário

    /// Insetos pequenos voando: borboletas (asas batendo) e abelhas/mosquitinhos (zumbindo).
    private func addInsects() {
        let wingColors = [UIColor(hex: 0xFFB347), UIColor(hex: 0x9DB8FF), UIColor(hex: 0xFFF2A8), UIColor(hex: 0xF4A6C1)]
        let wingGeo: [SCNPlane] = wingColors.map { c in
            let p = SCNPlane(width: 0.16, height: 0.13)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = c
            m.isDoubleSided = true
            p.materials = [m]
            return p
        }
        let bodyMat = SCNMaterial(); bodyMat.lightingModel = .constant; bodyMat.diffuse.contents = UIColor(white: 0.08, alpha: 1)
        let beeMat = SCNMaterial(); beeMat.lightingModel = .constant; beeMat.diffuse.contents = UIColor(hex: 0xE8B923)

        func path(_ n: SCNNode, span: Float, hMin: Float, hMax: Float) {
            var steps: [SCNAction] = []
            for _ in 0..<6 {
                let dx = CGFloat.random(in: -Double(span)...Double(span))
                let dz = CGFloat.random(in: -Double(span)...Double(span))
                let dy = CGFloat.random(in: -0.5...0.5)
                let mv = SCNAction.moveBy(x: dx, y: dy, z: dz, duration: Double.random(in: 5...9))
                mv.timingMode = .easeInEaseOut
                steps.append(.group([mv, .rotateTo(x: 0, y: CGFloat(atan2(dx, dz)), z: 0, duration: 0.8, usesShortestUnitArc: true)]))
            }
            let back = steps.reversed().compactMap { a -> SCNAction? in a }   // volta aproximando o ponto de partida
            _ = back
            n.runAction(.repeatForever(.sequence(steps + steps.map { $0.reversed() })))
            _ = (hMin, hMax)
        }

        for i in 0..<6 {
            let butterfly = i < 3
            let root = SCNNode()
            root.castsShadow = false
            let a = Float.random(in: 0..<(2 * .pi))
            let r = Float.random(in: 3...26)
            root.position = SCNVector3(cos(a) * r, Float.random(in: 0.5...2.2), sin(a) * r)
            let flyer = SCNNode()
            root.addChildNode(flyer)

            if butterfly {
                let body = SCNCapsule(capRadius: 0.012, height: 0.1)
                body.materials = [bodyMat]
                let bn = SCNNode(geometry: body); bn.eulerAngles.x = .pi / 2
                flyer.addChildNode(bn)
                let wg = wingGeo.randomElement()!
                for side: Float in [-1, 1] {
                    let pivot = SCNNode()
                    let wing = SCNNode(geometry: wg)
                    wing.position = SCNVector3(side * 0.08, 0, 0)
                    wing.eulerAngles.x = -.pi / 2
                    pivot.addChildNode(wing)
                    let up = SCNAction.rotateTo(x: 0, y: 0, z: CGFloat(side) * 0.9, duration: 0.18)
                    let down = SCNAction.rotateTo(x: 0, y: 0, z: CGFloat(-side) * 0.5, duration: 0.18)
                    pivot.runAction(.repeatForever(.sequence([up, down])))
                    flyer.addChildNode(pivot)
                }
                // sobe e desce enquanto voa
                let bob = SCNAction.sequence([.moveBy(x: 0, y: 0.18, z: 0, duration: 0.5), .moveBy(x: 0, y: -0.18, z: 0, duration: 0.5)])
                flyer.runAction(.repeatForever(bob))
            } else {
                let body = SCNSphere(radius: 0.028)
                body.segmentCount = 8
                body.materials = [i % 2 == 0 ? beeMat : bodyMat]
                flyer.addChildNode(SCNNode(geometry: body))
                let wing = SCNPlane(width: 0.05, height: 0.025)
                let wm = SCNMaterial(); wm.lightingModel = .constant
                wm.diffuse.contents = UIColor(white: 1, alpha: 0.55); wm.isDoubleSided = true
                wing.materials = [wm]
                for side: Float in [-1, 1] {
                    let w = SCNNode(geometry: wing)
                    w.position = SCNVector3(side * 0.035, 0.025, 0)
                    w.eulerAngles.x = -.pi / 2
                    w.runAction(.repeatForever(.sequence([
                        .rotateTo(x: -.pi / 2, y: 0, z: CGFloat(side) * 0.7, duration: 0.03),
                        .rotateTo(x: -.pi / 2, y: 0, z: CGFloat(-side) * 0.3, duration: 0.03)])))
                    flyer.addChildNode(w)
                }
                // zumbido: tremor rápido
                let jit = SCNAction.sequence([
                    .moveBy(x: 0.05, y: 0.03, z: -0.04, duration: 0.09),
                    .moveBy(x: -0.08, y: -0.05, z: 0.06, duration: 0.11),
                    .moveBy(x: 0.03, y: 0.02, z: -0.02, duration: 0.1)])
                flyer.runAction(.repeatForever(jit))
            }
            path(root, span: butterfly ? 5 : 3, hMin: 0.5, hMax: 2.5)
            scene.rootNode.addChildNode(root)
            root.isHidden = environment?.light.phase == .night
            dayInsects.append(root)
        }
    }

    /// Arbustos espalhados pela clareira inteira, longe das árvores. Todos numa malha só.
    private static func bushes() -> SCNNode {
        var mesh = LeafMesh()
        let greens: [UInt32] = [0x3F7F34, 0x4C8C3A, 0x356B2E, 0x5E8F3A, 0x2F6A3A]
        var placed: [SIMD2<Float>] = []
        for _ in 0..<26 {
            var p = SIMD2<Float>(0, 0)
            for _ in 0..<14 {
                let ang = Float.random(in: 0..<(2 * .pi))
                let d = Float.random(in: 12...38)
                p = SIMD2(cos(ang) * d, sin(ang) * d)
                if placed.allSatisfy({ simd_distance($0, p) > 5 }) { break }
            }
            placed.append(p)
            let c = UIColor(hex: greens.randomElement()!)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            TreeBuilder.addBush(into: &mesh, at: SIMD3(p.x, 0, p.y),
                                base: SIMD4(Float(r), Float(g), Float(b), 1),
                                size: Float.random(in: 0.8...1.6))
        }
        let node = SCNNode(geometry: mesh.geometry(material: TreeBuilder.leafMaterial(reach: 0.35)))
        node.castsShadow = false
        return node
    }

    private static func flowers() -> SCNNode {
        let parent = SCNNode()
        let colors = [UIColor(hex: 0xFFF3B0), UIColor(hex: 0xF4A6C1), UIColor(hex: 0xC9B6FF), UIColor.white]
        let mats = colors.map { c -> SCNMaterial in
            let m = SCNMaterial()
            m.lightingModel = .lambert
            m.diffuse.contents = c
            m.emission.contents = c.withAlphaComponent(0.25)
            return m
        }
        for _ in 0..<160 {
            let s = SCNSphere(radius: CGFloat.random(in: 0.05...0.09))
            s.segmentCount = 6
            s.materials = [mats.randomElement()!]
            let n = SCNNode(geometry: s)
            let a = Float.random(in: 0..<(2 * .pi))
            let r = Float.random(in: 3...30)
            n.position = SCNVector3(cos(a) * r, 0.12, sin(a) * r)
            parent.addChildNode(n)
        }
        let flat = parent.flattenedClone()
        flat.castsShadow = false
        return flat
    }

    /// Ladrilho de grama sem emendas: manchas suaves, milhares de traços de folha, trevos e terra.
    static let grassTexture: UIImage = {
        let n: CGFloat = 512
        let size = CGSize(width: n, height: n)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor(hex: 0x2C5C26).setFill()   // base escura: o que aparecer entre as folhas parece sombra de grama
            ctx.fill(CGRect(origin: .zero, size: size))

            // desenha nas bordas também do outro lado, para o ladrilho emendar sem costura
            func wrapped(_ x: CGFloat, _ y: CGFloat, _ reach: CGFloat, _ draw: (CGFloat, CGFloat) -> Void) {
                for dx in [-n, 0, n] where x + dx > -reach && x + dx < n + reach {
                    for dy in [-n, 0, n] where y + dy > -reach && y + dy < n + reach {
                        draw(x + dx, y + dy)
                    }
                }
            }

            // manchas suaves
            for _ in 0..<70 {
                let x = CGFloat.random(in: 0..<n), y = CGFloat.random(in: 0..<n)
                let r = CGFloat.random(in: 18...70)
                let light = Bool.random()
                let c = light ? UIColor(red: 0.42, green: 0.62, blue: 0.27, alpha: 0.18)
                              : UIColor(red: 0.13, green: 0.30, blue: 0.12, alpha: 0.22)
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [c.cgColor, c.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
                wrapped(x, y, r) { px, py in
                    cg.drawRadialGradient(g, startCenter: CGPoint(x: px, y: py), startRadius: 0,
                                          endCenter: CGPoint(x: px, y: py), endRadius: r, options: [])
                }
            }

            // terra aparecendo aqui e ali
            for _ in 0..<90 {
                let x = CGFloat.random(in: 0..<n), y = CGFloat.random(in: 0..<n)
                let r = CGFloat.random(in: 0.6...1.6)
                UIColor(red: 0.30, green: 0.22, blue: 0.13, alpha: CGFloat.random(in: 0.3...0.6)).setFill()
                wrapped(x, y, 4) { px, py in cg.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 1.5)) }
            }

            // traços curtos em todas as direções: visto de cima, o chão já parece grama
            // (a geometria por cima dá o volume; isto fecha o que sobra entre as folhas)
            let tones: [(CGFloat, CGFloat, CGFloat)] = [
                (0.13, 0.28, 0.11), (0.17, 0.35, 0.13), (0.21, 0.42, 0.16), (0.26, 0.49, 0.18),
                (0.32, 0.55, 0.21), (0.39, 0.61, 0.25), (0.47, 0.66, 0.29), (0.55, 0.70, 0.33),
            ]
            cg.setLineCap(.round)
            for pass in 0..<tones.count {
                let (r, g, b) = tones[pass]
                for _ in 0..<2600 {
                    let x = CGFloat.random(in: 0..<n), y = CGFloat.random(in: 0..<n)
                    let len = CGFloat.random(in: 3...9)
                    let ang = CGFloat.random(in: 0..<(2 * .pi))
                    let dx = cos(ang) * len, dy = sin(ang) * len
                    cg.setStrokeColor(red: r, green: g, blue: b, alpha: CGFloat.random(in: 0.5...0.95))
                    cg.setLineWidth(CGFloat.random(in: 0.9...1.9))
                    wrapped(x, y, 11) { px, py in
                        cg.move(to: CGPoint(x: px, y: py))
                        cg.addQuadCurve(to: CGPoint(x: px + dx, y: py + dy),
                                        control: CGPoint(x: px + dx * 0.4 + CGFloat.random(in: -1.5...1.5),
                                                         y: py + dy * 0.4 + CGFloat.random(in: -1.5...1.5)))
                        cg.strokePath()
                    }
                }
            }

            // trevinhos
            for _ in 0..<55 {
                let x = CGFloat.random(in: 0..<n), y = CGFloat.random(in: 0..<n)
                UIColor(red: 0.20, green: 0.48, blue: 0.18, alpha: 0.9).setFill()
                wrapped(x, y, 6) { px, py in
                    for k in 0..<3 {
                        let a = CGFloat(k) * 2.094
                        cg.fillEllipse(in: CGRect(x: px + cos(a) * 2.2 - 2, y: py + sin(a) * 2.2 - 2, width: 4, height: 4))
                    }
                }
            }
        }
    }()

    /// Variação grande e suave (multiplicada sobre a grama).
    static let patchTexture: UIImage = {
        let n: CGFloat = 256
        let size = CGSize(width: n, height: n)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor(white: 0.93, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for _ in 0..<40 {
                let x = CGFloat.random(in: 0..<n), y = CGFloat.random(in: 0..<n)
                let r = CGFloat.random(in: 25...80)
                let v = CGFloat.random(in: 0.72...1.0)
                let c = UIColor(red: v, green: min(v + 0.03, 1), blue: v * 0.95, alpha: 0.5)
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [c.cgColor, c.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
                for dx in [-n, 0, n] { for dy in [-n, 0, n] {
                    cg.drawRadialGradient(g, startCenter: CGPoint(x: x + dx, y: y + dy), startRadius: 0,
                                          endCenter: CGPoint(x: x + dx, y: y + dy), endRadius: r, options: [])
                } }
            }
        }
    }()

    private static func skyImage() -> UIImage {
        let size = CGSize(width: 8, height: 512)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor(hex: 0x0E1E33).cgColor, UIColor(hex: 0x24496A).cgColor,
                          UIColor(hex: 0x6E8F86).cgColor, UIColor(hex: 0x30584A).cgColor]
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                               locations: [0, 0.45, 0.72, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    func mixed(with other: UIColor, _ t: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t,
                       blue: b1 + (b2 - b1) * t, alpha: 1)
    }
}

extension EnvironmentValues {
    /// Liga para a floresta trocar de câmera e de luz sem animar.
    @Entry var forestInstant = false
    /// O que cobre a cena: barra de cima, painel de baixo (em pé) ou coluna da direita (deitado).
    @Entry var forestInsets = EdgeInsets()
}
