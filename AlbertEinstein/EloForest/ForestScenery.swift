#if DEBUG
import SceneKit
import UIKit
import simd

/// Sorteio que se repete (SplitMix64): a mesma semente dá sempre a mesma paisagem.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A paisagem do Elo: anel de montanhas, nuvens e, à noite, lua e estrelas atrás delas.
enum ForestScenery {
    /// Distância mínima do pé de qualquer monte ao centro da floresta.
    private static let clearing: Float = 64
    /// Bem além das montanhas e baixa: aparece por trás da crista ao olhar o horizonte.
    static let moonPosition = SCNVector3(-150, 23, -238)

    static func mountains() -> SCNNode {
        var rng = SeededRandom(state: 0x5EED_E10)
        var pos: [SCNVector3] = [], nrm: [SCNVector3] = [], col: [SIMD4<Float>] = [], idx: [UInt32] = []
        let sun = simd_normalize(SIMD3<Float>(-0.35, 0.8, 0.45))
        let fog = SIMD3<Float>(0.89, 0.96, 0.86)

        func mountain(cx: Float, cz: Float, radius R: Float, height H0: Float, far: Float, allowTwin: Bool = true,
                      kind fixed: Int? = nil) {
            // cada montanha sorteia um tipo: pico nevado, pico de rocha, morro verde ou pico azulado
            let kind = fixed ?? Int.random(in: 0..<5, using: &rng)
            let n = kind == 2 ? Int.random(in: 9...11, using: &rng) : Int.random(in: 6...9, using: &rng)
            let rot = Float.random(in: 0..<(2 * .pi), using: &rng)
            // o pé do monte nunca chega perto da floresta: se chegaria, ele vai para trás
            let away = max(hypot(cx, cz), 1)
            let push = max(1, (Self.clearing + R * 1.25) / away)
            let cx = cx * push, cz = cz * push
            let base: Float = -2
            let H = kind == 2 ? H0 * 0.55 : (kind == 1 ? H0 * 0.85 : H0)
            let rings: [(Float, Float)]
            switch kind {
            case 1:  rings = [(1.0, 0), (0.62, 0.34), (0.40, 0.66), (0.18, 0.90)]       // íngreme
            case 2:  rings = [(1.0, 0), (0.86, 0.26), (0.62, 0.52), (0.34, 0.76)]       // arredondado
            case 3:  rings = [(1.0, 0), (0.70, 0.28), (0.44, 0.58), (0.22, 0.82)]
            default: rings = [(1.0, 0), (0.74, 0.30), (0.50, 0.56), (0.27, 0.80)]
            }
            var pts: [[SIMD3<Float>]] = []
            for (sc, fr) in rings {
                var ring: [SIMD3<Float>] = []
                for i in 0..<n {
                    let a = rot + Float(i) / Float(n) * 2 * .pi + Float.random(in: -0.18...0.18, using: &rng)
                    let r = R * sc * Float.random(in: 0.78...1.25, using: &rng)
                    let y = base + H * fr * (fr == 0 ? 1 : Float.random(in: 0.86...1.12, using: &rng))
                    ring.append(SIMD3(cx + cos(a) * r, y, cz + sin(a) * r))
                }
                pts.append(ring)
            }
            let apex = SIMD3<Float>(cx + Float.random(in: -2.5...2.5, using: &rng), base + H * Float.random(in: 0.95...1.06, using: &rng), cz + Float.random(in: -2.5...2.5, using: &rng))
            let snowLine = Float.random(in: 0.5...0.72, using: &rng)
            let tintK = Float.random(in: 0.9...1.1, using: &rng)

            func color(_ f: Float) -> SIMD3<Float> {
                var c: SIMD3<Float>
                switch kind {
                case 1:   // rocha nua, sem neve
                    c = f < 0.16 ? SIMD3(0.36, 0.46, 0.36) : (f < 0.6 ? SIMD3(0.52, 0.47, 0.44) : SIMD3(0.66, 0.62, 0.60))
                case 2:   // morro todo verde
                    c = f < 0.5 ? SIMD3(0.30, 0.39, 0.34) : SIMD3(0.42, 0.48, 0.42)
                case 3:   // azulado, com neve só no alto
                    c = f < 0.2 ? SIMD3(0.30, 0.48, 0.46) : (f < 0.74 ? SIMD3(0.44, 0.54, 0.57) : SIMD3(0.95, 0.97, 0.97))
                default:  // clássico: mata, rocha e neve
                    if f < 0.22 { c = SIMD3(0.32, 0.58, 0.44) }
                    else if f < snowLine { c = SIMD3(0.46, 0.56, 0.62) }
                    else { c = SIMD3(0.97, 0.99, 0.98) }
                    if f >= snowLine - 0.1 && f < snowLine + 0.06 && Float.random(in: 0...1, using: &rng) < 0.45 { c = SIMD3(0.93, 0.97, 0.96) }
                }
                return c * tintK
            }
            func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ f: Float) {
                var nn = simd_cross(b - a, c - a)
                if simd_length(nn) < 1e-6 { return }
                nn = simd_normalize(nn)
                let mid = (a + b + c) / 3
                if simd_dot(nn, SIMD3(mid.x - cx, 0.4, mid.z - cz)) < 0 { nn = -nn }
                let lit = 0.62 + 0.5 * max(0, simd_dot(nn, sun))
                var cc = color(f) * lit * Float.random(in: 0.94...1.06, using: &rng)
                cc = cc + (fog - cc) * far              // as de trás ficam mais claras (névoa)
                for p in [a, b, c] {
                    idx.append(UInt32(pos.count))
                    pos.append(SCNVector3(p.x, p.y, p.z))
                    nrm.append(SCNVector3(nn.x, nn.y, nn.z))
                    col.append(SIMD4(min(cc.x, 1), min(cc.y, 1), min(cc.z, 1), 1))
                }
            }
            for k in 0..<(rings.count - 1) {
                let f = (rings[k].1 + rings[k + 1].1) / 2
                for i in 0..<n {
                    let j = (i + 1) % n
                    face(pts[k][i], pts[k][j], pts[k + 1][j], f)
                    face(pts[k][i], pts[k + 1][j], pts[k + 1][i], f)
                }
            }
            for i in 0..<n { face(pts[3][i], pts[3][(i + 1) % n], apex, 0.92) }
            // picos gêmeos: uma montanha menor encostada na principal
            if allowTwin && kind != 2 && Float.random(in: 0...1, using: &rng) < 0.35 {
                let a = Float.random(in: 0..<(2 * .pi), using: &rng)
                mountain(cx: cx + cos(a) * R * 0.9, cz: cz + sin(a) * R * 0.9, radius: R * 0.6,
                         height: H0 * Float.random(in: 0.45...0.7, using: &rng), far: far, allowTwin: false)
            }
        }

        // fileira da frente (mais baixa) e fileira de trás (mais alta e enevoada)
        let moonAngle = atan2(moonPosition.z, moonPosition.x)
        func valley(_ a: Float) -> Float {
            let gap = abs(atan2(sin(a - moonAngle), cos(a - moonAngle)))
            return min(1, max(0, (gap - 0.2) / 0.3))
        }
        for i in 0..<20 {
            let a = Float(i) / 20 * 2 * .pi + Float.random(in: -0.1...0.1, using: &rng)
            let d = Float.random(in: 88...112, using: &rng)
            mountain(cx: cos(a) * d, cz: sin(a) * d, radius: Float.random(in: 16...32, using: &rng),
                     height: 9 + (Float.random(in: 18...46, using: &rng) - 9) * valley(a), far: 0.0, allowTwin: valley(a) > 0.9, kind: valley(a) < 0.5 ? 0 : nil)
        }
        for i in 0..<18 {
            let a = (Float(i) + 0.5) / 18 * 2 * .pi + Float.random(in: -0.12...0.12, using: &rng)
            let d = Float.random(in: 138...170, using: &rng)
            mountain(cx: cos(a) * d, cz: sin(a) * d, radius: Float.random(in: 24...46, using: &rng),
                     height: 23 + (Float.random(in: 34...76, using: &rng) - 23) * valley(a), far: 0.25, allowTwin: valley(a) > 0.9, kind: valley(a) < 0.5 ? 0 : nil)
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm),
                                             LeafMesh.colorSource(col)],
                                   elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .constant        // a luz de cada face já vem nas cores; a hora entra pelo `multiply`
        m.diffuse.contents = UIColor.white
        m.isDoubleSided = true
        geometry.materials = [m]
        let node = SCNNode(geometry: geometry)
        node.castsShadow = false
        return node
    }

    static func clouds() -> SCNNode {
        let parent = SCNNode()
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = UIColor(hex: 0xF1F8EE)
        material.emission.contents = UIColor(white: 0.18, alpha: 1)
        let sphere = SCNSphere(radius: 1)
        sphere.segmentCount = 8
        sphere.materials = [material]
        for i in 0..<9 {
            let cloud = SCNNode()
            let blobs = Int.random(in: 3...5)
            for k in 0..<blobs {
                let blob = SCNNode(geometry: sphere)
                let r = Float.random(in: 3.5...6)
                blob.scale = SCNVector3(r, r * 0.55, r * 0.85)
                blob.position = SCNVector3((Float(k) - Float(blobs) / 2) * 4.5, Float.random(in: -0.6...1.2),
                                           Float.random(in: -1.5...1.5))
                cloud.addChildNode(blob)
            }
            let a = Float(i) / 9 * 2 * .pi + Float.random(in: -0.2...0.2)
            let d = Float.random(in: 100...150)
            cloud.position = SCNVector3(cos(a) * d, Float.random(in: 34...56), sin(a) * d)
            cloud.eulerAngles.y = Float.random(in: 0...(2 * .pi))
            parent.addChildNode(cloud)
        }
        // sem `flattenedClone`: com nós em dois níveis ele perdia a posição das nuvens
        parent.castsShadow = false
        return parent
    }

    /// Lua com halo e estrelas. Respeitam a profundidade: as montanhas passam na frente.
    static func nightSky() -> SCNNode {
        let sky = SCNNode()

        func material(_ contents: Any, additive: Bool = false) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = contents
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true
            m.isDoubleSided = true
            if additive { m.blendMode = .add }
            return m
        }

        let size: CGFloat = 256
        let inner = UIColor(red: 0.75, green: 0.85, blue: 1, alpha: 0.85)
        let glow = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
            let colors = [inner.cgColor, inner.withAlphaComponent(0.3).cgColor, inner.withAlphaComponent(0).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                      locations: [0, 0.3, 1])!
            let center = CGPoint(x: size / 2, y: size / 2)
            context.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                                 endCenter: center, endRadius: size / 2, options: [])
        }

        let moon = SCNNode()
        moon.position = moonPosition
        moon.constraints = [SCNBillboardConstraint()]
        let halo = SCNPlane(width: 90, height: 90)
        halo.materials = [material(glow, additive: true)]
        let haloNode = SCNNode(geometry: halo)
        haloNode.renderingOrder = 10
        moon.addChildNode(haloNode)
        let disc = SCNPlane(width: 22, height: 22)
        disc.cornerRadius = 11
        disc.cornerSegmentCount = 24
        disc.materials = [material(UIColor(red: 0.96, green: 0.97, blue: 0.9, alpha: 1))]
        let discNode = SCNNode(geometry: disc)
        discNode.renderingOrder = 11
        moon.addChildNode(discNode)
        sky.addChildNode(moon)

        // estrelas: pontinhos numa cúpula bem além das montanhas
        var pos: [SCNVector3] = [], idx: [UInt32] = []
        for _ in 0..<420 {
            let a = Float.random(in: 0..<(2 * .pi)), e = Float.random(in: 0.06...1.3)
            let r: Float = 320
            let c = SIMD3<Float>(cos(a) * cos(e) * r, sin(e) * r, sin(a) * cos(e) * r)
            let s = Float.random(in: 0.9...1.9)
            let corners = [c + SIMD3(s, 0, 0), c + SIMD3(0, s, 0), c + SIMD3(-s, 0, 0), c + SIMD3(0, -s, 0)]
            let base = UInt32(pos.count)
            pos += corners.map { SCNVector3($0.x, $0.y, $0.z) }
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        let stars = SCNGeometry(sources: [SCNGeometrySource(vertices: pos)],
                                elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        stars.materials = [material(UIColor.white)]
        let starNode = SCNNode(geometry: stars)
        starNode.renderingOrder = 9
        sky.addChildNode(starNode)
        sky.castsShadow = false
        return sky
    }
}
#endif
