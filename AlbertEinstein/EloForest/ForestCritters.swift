import SceneKit
import UIKit
import simd

/// Borboletas (de dia) e vagalumes (à noite), como no Elo: passeiam pela clareira e, com uma árvore
/// em foco, pousam em círculo ao redor dela. Os mesmos bichos voam direto de uma árvore para a outra.
final class ForestCritters {
    struct Perch: Equatable {
        let center: SIMD3<Float>
        let radius: Float
    }

    private final class Critter {
        let node = SCNNode()
        let wings: [SCNNode]
        /// Só nos vagalumes: o brilho em volta e o abdômen que piscam.
        var halo: SCNNode?
        var abdomen: SCNNode?
        // passeio solto pela clareira
        let c0: SIMD3<Float>, amp: SIMD3<Float>, speed: SIMD3<Float>, phase: SIMD3<Float>
        // viagem em curso: de onde saiu, quando e quanto leva
        var from = SIMD3<Float>(repeating: 0)
        var start: Float = 0
        var duration: Float = 0.001
        var last = SIMD3<Float>(repeating: 0)

        init(wings: [SCNNode]) {
            self.wings = wings
            let a = Float.random(in: 0..<(2 * .pi)), r = Float.random(in: 6...26)
            c0 = SIMD3(cos(a) * r, Float.random(in: 0.8...1.8), sin(a) * r)
            amp = SIMD3(Float.random(in: 3...9), Float.random(in: 0.2...0.5), Float.random(in: 3...9))
            speed = SIMD3(Float.random(in: 0.025...0.07), Float.random(in: 0.3...0.7), Float.random(in: 0.025...0.07))
            phase = SIMD3(Float.random(in: 0..<6.28), Float.random(in: 0..<6.28), Float.random(in: 0..<6.28))
        }

        func wander(_ t: Float) -> SIMD3<Float> {
            SIMD3(c0.x + sin(t * speed.x + phase.x) * amp.x,
                  c0.y + sin(t * speed.y + phase.y) * amp.y,
                  c0.z + cos(t * speed.z + phase.z) * amp.z)
        }
    }

    let root = SCNNode()
    private let butterflyRoot = SCNNode()
    private let fireflyRoot = SCNNode()
    private var butterflies: [Critter] = []
    private var fireflies: [Critter] = []
    private var perch: Perch?
    private var scale: Float = 1
    private var night = false
    private var now: Float = 0
    /// Reduzir Movimento: sem voo; os bichos aparecem já no lugar.
    var calm = false

    init() {
        root.name = "critters"
        root.addChildNode(butterflyRoot)
        root.addChildNode(fireflyRoot)
        fireflyRoot.isHidden = true
        let wing = Self.wingMaterial()
        for _ in 0..<16 { butterflies.append(Self.butterfly(wing)) }
        let glow = Self.glowImage()
        for _ in 0..<24 { fireflies.append(Self.firefly(glow)) }
        for c in butterflies { butterflyRoot.addChildNode(c.node) }
        for c in fireflies { fireflyRoot.addChildNode(c.node) }
        for c in butterflies + fireflies {
            c.node.simdPosition = c.wander(0)
            c.from = c.node.simdPosition
        }
        root.runAction(.repeatForever(.customAction(duration: 100_000) { [weak self] _, t in
            self?.update(Float(t))
        }))
    }

    /// Árvore em foco (nil: voltam a passear).
    func gather(at next: Perch?, size: Float = 1) {
        if size != scale {
            scale = size
            for c in butterflies + fireflies { c.node.simdScale = SIMD3(repeating: size) }
        }
        guard next != perch else { return }
        perch = next
        depart(night ? fireflies : butterflies)
    }

    func setNight(_ on: Bool) {
        guard on != night else { return }
        night = on
        butterflyRoot.isHidden = on
        fireflyRoot.isHidden = !on
        depart(on ? fireflies : butterflies)
    }

    /// Cada um sai de onde está, num instante um pouco diferente, direto para o novo destino.
    private func depart(_ flock: [Critter]) {
        for (i, c) in flock.enumerated() {
            c.from = c.node.simdPosition
            c.start = now + Float(i % 8) * 0.07 + Float.random(in: 0...0.2)
            let distance = simd_distance(c.from, goal(c, i, of: flock.count, at: now))
            // voo calmo: cerca de 2,5 unidades por segundo, mesmo de longe
            c.duration = min(max(distance / 2.5, 2.5), 11)
        }
        if calm { place(flock, settled: true) }
    }

    /// Lugar no círculo (duas fileiras) ou, sem árvore em foco, o passeio.
    private func goal(_ c: Critter, _ i: Int, of count: Int, at t: Float) -> SIMD3<Float> {
        guard let perch else { return c.wander(t) }
        let angle = Float(i) / Float(count) * 2 * .pi + 0.3
        let r = perch.radius * (i % 2 == 0 ? 0.82 : 0.72)
        let height: Float = night ? 0.34 : 0.45
        return perch.center + SIMD3(cos(angle) * r, height + sin(t * 1.3 + c.phase.y) * 0.025, sin(angle) * r)
    }

    private func update(_ t: Float) {
        now = t
        // com a rede aberta a cena esconde os bichos: não calcula nada
        guard root.opacity > 0 else { return }
        place(night ? fireflies : butterflies, settled: false)
    }

    private func place(_ flock: [Critter], settled: Bool) {
        let t = now
        for (i, c) in flock.enumerated() {
            let raw = settled ? 1 : min(max((t - c.start) / c.duration, 0), 1)
            let k = raw * raw * (3 - 2 * raw)
            let goal = goal(c, i, of: flock.count, at: t)
            var p = simd_mix(c.from, goal, SIMD3(repeating: k))
            p.y += sin(k * .pi) * min(1.4, simd_distance(c.from, goal) * 0.09)     // voo em arco
            c.node.simdPosition = p

            let landed = perch != nil && raw >= 1
            // voando, olham para onde vão; pousados, para a árvore
            if landed, let perch {
                c.node.eulerAngles.y = atan2(perch.center.x - p.x, perch.center.z - p.z)
            } else if simd_distance(p, c.last) > 0.002 {
                c.node.eulerAngles.y = atan2(p.x - c.last.x, p.z - c.last.z)
            }
            c.last = p

            // antes de partir, quem já estava pousado continua de asas paradas
            let resting = landed || (raw == 0 && simd_distance(p, c.wander(t)) > 0.5)
            // voando, batem as asas; pousada, a borboleta abre e fecha devagar e o vagalume fica parado
            let beat: Float = night ? 38 : 14
            let rest: Float = night ? 0.35 : 0.7 + sin(t * 1.6 + c.phase.x) * 0.45
            let flap = resting ? rest : sin(t * beat + c.phase.x) * 0.8
            c.wings[0].eulerAngles.z = -flap
            c.wings[1].eulerAngles.z = flap

            if let halo = c.halo, let abdomen = c.abdomen {
                let on = 0.45 + 0.55 * (0.55 + 0.45 * sin(t * (1.6 + c.speed.y) + c.phase.y))
                halo.opacity = CGFloat(min(1, on * (landed ? 1.2 : 0.8)))
                abdomen.opacity = CGFloat(0.35 + 0.65 * on)
            }
        }
    }

    // MARK: - Modelos

    private static func flat(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.isDoubleSided = true
        return m
    }

    /// Um par de asas presas ao corpo: [esquerda, direita].
    private static func wings(_ material: SCNMaterial, size: CGSize, offset: Float, on body: SCNNode) -> [SCNNode] {
        let plane = SCNPlane(width: size.width, height: size.height)
        plane.materials = [material]
        return [Float(-1), 1].map { side in
            let pivot = SCNNode()
            let wing = SCNNode(geometry: plane)
            wing.position = SCNVector3(side * offset, 0, 0)
            wing.eulerAngles.x = -.pi / 2
            if side < 0 { wing.scale = SCNVector3(-1, 1, 1) }
            pivot.addChildNode(wing)
            body.addChildNode(pivot)
            return pivot
        }
    }

    private static func butterfly(_ wing: SCNMaterial) -> Critter {
        let body = SCNNode()
        let capsule = SCNCapsule(capRadius: 0.012, height: 0.1)
        capsule.materials = [flat(UIColor(white: 0.08, alpha: 1))]
        let torso = SCNNode(geometry: capsule)
        torso.eulerAngles.x = .pi / 2
        body.addChildNode(torso)
        body.scale = SCNVector3(1.6, 1.6, 1.6)
        let critter = Critter(wings: wings(wing, size: CGSize(width: 0.2, height: 0.16), offset: 0.1, on: body))
        critter.node.addChildNode(body)
        critter.node.castsShadow = false
        return critter
    }

    private static func firefly(_ glow: UIImage) -> Critter {
        let body = SCNNode()
        let capsule = SCNCapsule(capRadius: 0.028, height: 0.15)
        capsule.materials = [flat(UIColor(red: 0.1, green: 0.08, blue: 0.06, alpha: 1))]
        let torso = SCNNode(geometry: capsule)
        torso.eulerAngles.x = .pi / 2
        body.addChildNode(torso)
        let tail = SCNSphere(radius: 0.05)
        tail.segmentCount = 8
        tail.materials = [flat(UIColor(red: 0.9, green: 1, blue: 0.45, alpha: 1))]
        let abdomen = SCNNode(geometry: tail)
        abdomen.position = SCNVector3(0, -0.005, -0.1)
        body.addChildNode(abdomen)
        let wing = flat(UIColor(red: 0.85, green: 0.92, blue: 1, alpha: 0.55))
        let critter = Critter(wings: wings(wing, size: CGSize(width: 0.16, height: 0.07), offset: 0.08, on: body))

        let plane = SCNPlane(width: 0.55, height: 0.55)
        let light = flat(.white)
        light.diffuse.contents = glow
        light.blendMode = .add
        light.writesToDepthBuffer = false
        plane.materials = [light]
        let halo = SCNNode(geometry: plane)
        halo.constraints = [SCNBillboardConstraint()]
        halo.renderingOrder = 200

        critter.node.addChildNode(body)
        critter.node.addChildNode(halo)
        critter.node.castsShadow = false
        critter.halo = halo
        critter.abdomen = abdomen
        return critter
    }

    private static func glowImage() -> UIImage {
        let inner = UIColor(red: 0.85, green: 1, blue: 0.4, alpha: 0.9)
        let size: CGFloat = 96
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
            let colors = [inner.cgColor, inner.withAlphaComponent(0.3).cgColor, inner.withAlphaComponent(0).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                      locations: [0, 0.35, 1])!
            let center = CGPoint(x: size / 2, y: size / 2)
            context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                                 endCenter: center, endRadius: size / 2, options: [])
        }
    }

    /// Asa amarela de borboleta (lado direito): asa da frente, asa de trás, veias e pintinhas.
    private static func wingMaterial() -> SCNMaterial {
        let fill = UIColor(hex: 0xF6DA52), edge = UIColor(hex: 0x3A2E12)
        let size = CGSize(width: 160, height: 128)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let g = context.cgContext
            let fore = UIBezierPath()
            fore.move(to: CGPoint(x: 2, y: 56))
            fore.addCurve(to: CGPoint(x: 150, y: 10), controlPoint1: CGPoint(x: 30, y: 0), controlPoint2: CGPoint(x: 112, y: -6))
            fore.addCurve(to: CGPoint(x: 94, y: 70), controlPoint1: CGPoint(x: 164, y: 40), controlPoint2: CGPoint(x: 132, y: 66))
            fore.addLine(to: CGPoint(x: 2, y: 62))
            fore.close()
            let hind = UIBezierPath()
            hind.move(to: CGPoint(x: 2, y: 64))
            hind.addCurve(to: CGPoint(x: 112, y: 112), controlPoint1: CGPoint(x: 40, y: 64), controlPoint2: CGPoint(x: 112, y: 70))
            hind.addCurve(to: CGPoint(x: 2, y: 78), controlPoint1: CGPoint(x: 100, y: 134), controlPoint2: CGPoint(x: 30, y: 128))
            hind.close()
            for path in [fore, hind] {
                g.saveGState()
                path.addClip()
                fill.setFill()
                g.fill(CGRect(origin: .zero, size: size))
                g.setStrokeColor(edge.withAlphaComponent(0.75).cgColor)
                g.setLineWidth(1.6)
                for i in 0..<7 {
                    g.move(to: CGPoint(x: 2, y: 62))
                    g.addLine(to: CGPoint(x: 150, y: CGFloat(i) * 20 - 2))
                }
                g.strokePath()
                g.restoreGState()
                g.setStrokeColor(edge.cgColor)
                g.setLineWidth(7)
                g.addPath(path.cgPath)
                g.strokePath()
            }
            UIColor.white.setFill()
            for p in [CGPoint(x: 126, y: 18), CGPoint(x: 140, y: 30), CGPoint(x: 100, y: 104), CGPoint(x: 84, y: 112)] {
                g.fillEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            }
        }
        let m = flat(.white)
        m.diffuse.contents = image
        m.transparencyMode = .aOne
        return m
    }
}
