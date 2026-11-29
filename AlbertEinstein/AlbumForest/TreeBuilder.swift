#if DEBUG
import SceneKit
import UIKit
import simd

/// Vento feito na GPU: cada vértice balança conforme o tempo e a posição,
/// então milhares de folhas e folhas de grama se mexem sem custo na CPU.
enum Wind {
    /// Folhas: cada uma treme SOZINHA, no seu ritmo e na sua fase, presa pelo cabo.
    ///
    /// O sorteio de cada folha viaja escondido no alfa da cor dos vértices (as 6 pontas de uma
    /// folha levam o mesmo número) e `texcoords[0].y` diz a que altura da folha o vértice está:
    /// 1 no cabo, 0 na ponta. Assim a folha gira em volta do próprio cabo em vez de esticar,
    /// e vizinhas nunca se mexem juntas — nada de onda varrendo a copa.
    static let leaves = """
    #pragma arguments
    float windStrength;
    float windReach;
    #pragma body
    float t = scn_frame.time;
    float seed = _geometry.color.a;
    _geometry.color.a = 1.0;              // o recorte da folha vem da textura, não daqui
    float lever = 1.0 - _geometry.texcoords[0].y;

    // o vento aperta e afrouxa; cada folha sente isso na sua hora
    float gust = 0.6 + 0.4 * sin(t * 0.37 + seed * 11.0);
    float amp = windStrength * (0.025 + 0.055 * seed) * lever * gust * (0.6 + 1.4 * windReach);

    float sp = 2.0 + 4.5 * seed;          // ritmo próprio
    float ph = seed * 39.0;               // fase própria
    float3 n = _geometry.normal;
    float3 side = normalize(cross(n, float3(0.37, 1.0, 0.21)) + 1e-4);

    _geometry.position.xyz += n * (sin(t * sp + ph) * amp)
                            + side * (sin(t * sp * 1.63 + ph * 2.1) * amp * 0.7)
                            + float3(0.0, cos(t * sp * 0.9 + ph * 1.3) * amp * 0.3, 0.0);
    """

    /// Grama em ladrilhos: o mesmo ladrilho se repete pelo chão, então a onda do vento e a
    /// variação de cor usam a posição NO MUNDO — senão todos os ladrilhos balançariam juntos
    /// e a repetição ficaria à vista.
    static let grassTiles = """
    #pragma arguments
    float windStrength;
    #pragma body
    float3 p = _geometry.position.xyz;
    float4 wp = scn_node.modelTransform * float4(p, 1.0);
    float t = scn_frame.time;
    float h = max(p.y, 0.0);
    float wave = sin(t * 1.4 - wp.x * 0.35 - wp.z * 0.2) * 0.5 + 0.5;
    float flutter = sin(t * 5.0 + wp.x * 3.7 + wp.z * 2.9);
    _geometry.position.x += (wave * 0.22 + flutter * 0.03) * h * windStrength;
    _geometry.position.z += (wave * 0.08 + flutter * 0.02) * h * windStrength;
    float v = sin(wp.x * 0.11) * sin(wp.z * 0.09) * 0.5 + sin(wp.x * 0.27 + wp.z * 0.19) * 0.25;
    _geometry.color.rgb *= 1.0 + 0.2 * v;
    _geometry.color.r *= 1.0 - 0.07 * v;
    """

    /// Recorte da folha: descarta os pixels transparentes da textura.
    static let cutout = """
    #pragma body
    if (_output.color.a < 0.45) { discard_fragment(); }
    """
}

/// Malha de folhas: cada folha é um quadrado com a textura recortada. Tudo numa geometria só.
struct LeafMesh {
    private var pos: [SIMD3<Float>] = []
    private var nrm: [SIMD3<Float>] = []
    private var uv: [SIMD2<Float>] = []
    private var col: [SIMD4<Float>] = []
    private var idx: [UInt32] = []

    var isEmpty: Bool { idx.isEmpty }

    mutating func addLeaf(at c: SIMD3<Float>, normal n0: SIMD3<Float>, hint: SIMD3<Float>,
                          width: Float, length: Float, color: SIMD4<Float>) {
        let n = simd_normalize(n0 + SIMD3<Float>.random(in: -0.35...0.35))
        // eixo da folha: aleatório no plano da normal, puxado pela direção sugerida
        var a = simd_cross(n, SIMD3<Float>(0.3, 1, 0.2))
        if simd_length(a) < 0.01 { a = simd_cross(n, SIMD3<Float>(1, 0, 0)) }
        a = simd_normalize(a)
        let b = simd_normalize(simd_cross(n, a))
        let ang = Float.random(in: 0..<(2 * .pi))
        var v = a * cos(ang) + b * sin(ang)
        v = simd_normalize(v + hint)
        let u = simd_normalize(simd_cross(v, n))

        let base = c - v * length * 0.35
        let tip = base + v * length
        let hw = width * 0.5
        // A folha não é um papel plano: ela dobra para cima ao longo do nervo central.
        // Isso dá o vinco e faz cada metade pegar a luz de um jeito, que é o que falta
        // para a folha parecer de verdade.
        let fold = n * (width * 0.17)
        let nL = simd_normalize(n - u * 0.5)
        let nR = simd_normalize(n + u * 0.5)
        let i = UInt32(pos.count)
        pos += [base - u * hw, base + fold, base + u * hw,
                tip - u * hw, tip + fold * 0.7, tip + u * hw]
        nrm += [nL, n, nR, nL, n, nR]
        uv += [SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1),
               SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0)]
        // sorteio da folha: o mesmo nos 6 vértices, para ela se mexer inteira
        var c = color
        c.w = Float.random(in: 0...1)
        col += [c, c, c, c, c, c]
        idx += [i, i + 1, i + 4, i, i + 4, i + 3,
                i + 1, i + 2, i + 5, i + 1, i + 5, i + 4]
    }

    func geometry(material: SCNMaterial) -> SCNGeometry {
        let g = SCNGeometry(sources: [
            SCNGeometrySource(vertices: pos.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(normals: nrm.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }),
            Self.colorSource(col),
        ], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [material]
        return g
    }

    /// As cores chegam em sRGB; o SceneKit lê cor de vértice como linear, então convertemos.
    static func colorSource(_ srgb: [SIMD4<Float>]) -> SCNGeometrySource {
        func lin(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let colors = srgb.map { SIMD4<Float>(lin($0.x), lin($0.y), lin($0.z), $0.w) }
        let data = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: data, semantic: .color, vectorCount: colors.count,
                                 usesFloatComponents: true, componentsPerVector: 4,
                                 bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                 dataStride: MemoryLayout<SIMD4<Float>>.stride)
    }
}

/// Malha de tubos (tronco e galhos): seção circular que segue uma curva, afinando até a ponta.
struct TubeMesh {
    private var pos: [SIMD3<Float>] = []
    private var nrm: [SIMD3<Float>] = []
    private var uv: [SIMD2<Float>] = []
    private var idx: [UInt32] = []

    var isEmpty: Bool { idx.isEmpty }

    mutating func addTube(points: [SIMD3<Float>], radii: [Float], sides: Int = 7, lobes: Float = 0, folds: Float = 0) {
        guard points.count >= 2, points.count == radii.count else { return }
        var pts = points
        var rad = radii
        // fecha a ponta com um bico curto
        let last = pts.count - 1
        let end = simd_normalize(pts[last] - pts[last - 1])
        pts.append(pts[last] + end * rad[last] * 0.5)
        rad.append(rad[last] * 0.12)
        let n = pts.count

        var tan: [SIMD3<Float>] = []
        for i in 0..<n {
            let a = pts[max(i - 1, 0)], b = pts[min(i + 1, n - 1)]
            tan.append(simd_normalize(b - a))
        }
        let ref: SIMD3<Float> = abs(tan[0].y) > 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
        var normal = simd_normalize(simd_cross(tan[0], ref))
        let first = UInt32(pos.count)
        var along: Float = 0
        // a textura repete um número inteiro de vezes em volta (sem emenda); troncos grossos repetem mais
        let wraps = Float(max(1, Int((radii[0] * 4).rounded())))
        let lobePhase = Float.random(in: 0..<(2 * .pi))
        let fluted = radii[0] > 0.1
        for i in 0..<n {
            if i > 0 {
                normal = simd_normalize(simd_quatf(from: tan[i - 1], to: tan[i]).act(normal))
                along += simd_length(pts[i] - pts[i - 1])
            }
            let bin = simd_cross(tan[i], normal)
            for s in 0...sides {
                let a = Float(s) / Float(sides) * 2 * .pi
                let d = normal * cos(a) + bin * sin(a)
                var r = rad[i]
                if fluted {
                    // casca ondulada em volta do tronco
                    r *= 1 + 0.035 * sin(a * 7 + along * 0.9) + 0.025 * sin(a * 12 - along * 1.4)
                }
                if lobes > 0 {
                    // raízes aparentes: muitas saliências pequenas e desiguais, que somem logo acima do
                    // chão (com quatro iguais a base desenhava um quadrado)
                    let roots = 0.6 * pow(max(0, sin(a * 7 + lobePhase)), 2)
                        + 0.4 * pow(max(0, sin(a * 11 + lobePhase * 2.3)), 2)
                    r *= 1 + lobes * 0.6 * exp(-along * 2.2) * roots
                }
                if folds > 0 {
                    // gomos verticais largos e irregulares (baobá)
                    r *= 1 + folds * (0.6 * sin(a * 5 + lobePhase) + 0.4 * sin(a * 9 - lobePhase * 1.7 + along * 0.5))
                }
                pos.append(pts[i] + d * r)
                nrm.append(d)
                uv.append(SIMD2(Float(s) / Float(sides) * wraps, along * 0.6))
            }
        }
        let ring = UInt32(sides + 1)
        for i in 0..<(n - 1) {
            for s in 0..<sides {
                let a = first + UInt32(i) * ring + UInt32(s)
                let b = a + 1, c = a + ring, d = c + 1
                idx += [a, c, b, b, c, d]
            }
        }
    }

    func geometry(material: SCNMaterial) -> SCNGeometry {
        let g = SCNGeometry(sources: [
            SCNGeometrySource(vertices: pos.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(normals: nrm.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }),
        ], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [material]
        return g
    }
}

/// Parâmetros da copa de uma árvore (galhos que se bifurcam e tufos de folhas nas pontas).
fileprivate struct Crown {
    var limbs = 3
    var limbLength: Float = 1.9
    var limbTilt: ClosedRange<Float> = 0.5...0.8     // ângulo com a vertical
    var limbRadius: Float = 0.15
    var depth = 2                                     // quantas vezes o galho se divide
    var childCount = 2
    var childScale: Float = 0.68
    var childSpread: Float = 0.7
    var side = 1                                      // galhos laterais nos galhos mestres
    var up: Float = 0.12                              // tendência de subir
    var droop: Float = 0                               // tendência de cair
    var clump = SIMD3<Float>(1.05, 0.85, 1.05)
    var clumpLeaves = 210
    var leafSize: Float = 0.5
    var strands = 0                                   // fios pendentes de folhas (salgueiro)
}

fileprivate func perpendicularBasis(_ d: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
    let ref: SIMD3<Float> = abs(d.y) > 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)
    let a = simd_normalize(simd_cross(d, ref))
    return (a, simd_cross(d, a))
}

/// Gera galhos (tubos) e folhas de uma copa, em coordenadas locais (origem = topo do tronco).
fileprivate final class CrownGen {
    var wood = TubeMesh()
    var leaves = LeafMesh()
    var clumps: [(center: SIMD3<Float>, radii: SIMD3<Float>)] = []
    var maxY: Float = 0
    var maxR: Float = 0
    let c: Crown
    let base: SIMD4<Float>

    init(_ c: Crown, base: SIMD4<Float>) {
        self.c = c
        self.base = base
    }

    func limbs(trunkDir: SIMD3<Float>, topRadius: Float) {
        for k in 0..<c.limbs {
            let yaw = (Float(k) + Float.random(in: -0.25...0.25)) / Float(c.limbs) * 2 * .pi
            let tilt = Float.random(in: c.limbTilt)
            var d = SIMD3<Float>(sin(tilt) * cos(yaw), cos(tilt), sin(tilt) * sin(yaw))
            d = simd_normalize(d + trunkDir * 0.35)
            branch(from: .zero, dir: d, length: c.limbLength * Float.random(in: 0.85...1.15),
                   r0: min(c.limbRadius, topRadius * 0.9), depth: c.depth, primary: true)
        }
    }

    private func branch(from p: SIMD3<Float>, dir d0: SIMD3<Float>, length: Float, r0: Float, depth: Int, primary: Bool) {
        let segs = 5
        var pts = [p]
        var rad = [r0]
        var d = simd_normalize(d0)
        var cur = p
        for i in 1...segs {
            let t = Float(i) / Float(segs)
            let jitter = SIMD3<Float>.random(in: -0.22...0.22)
            let grav = SIMD3<Float>(0, c.up * 0.15 - c.droop * 0.22 * t, 0)
            d = simd_normalize(d + jitter + grav)
            // galho nenhum mergulha para o chão: senão o tufo da ponta vira um "arbusto"
            // encostado no tronco
            if d.y < -0.02 { d.y = -0.02; d = simd_normalize(d) }
            cur += d * (length / Float(segs))
            pts.append(cur)
            rad.append(r0 * (1 - 0.5 * t))
        }
        wood.addTube(points: pts, radii: rad, sides: depth >= c.depth ? 8 : 6)

        if depth > 0 {
            let (a, b) = perpendicularBasis(d)
            if primary {
                for _ in 0..<c.side {
                    let i = Int.random(in: 2...3)
                    let ang = Float.random(in: 0..<(2 * .pi))
                    let ring: SIMD3<Float> = (a * cos(ang) + b * sin(ang)) * 0.9
                    let lift = SIMD3<Float>(0, c.up * 0.5, 0)
                    let sd = simd_normalize(d * 0.5 + ring + lift)
                    branch(from: pts[i], dir: sd, length: length * 0.55, r0: rad[i] * 0.65, depth: depth - 1, primary: false)
                }
            }
            for k in 0..<c.childCount {
                let ang = Float(k) / Float(c.childCount) * 2 * .pi + Float.random(in: -0.4...0.4)
                let ring: SIMD3<Float> = (a * cos(ang) + b * sin(ang)) * sin(c.childSpread)
                let fwd: SIMD3<Float> = d * cos(c.childSpread)
                let lift = SIMD3<Float>(0, c.up * 0.3, 0)
                let cd = simd_normalize(fwd + ring + lift)
                branch(from: cur, dir: cd, length: length * c.childScale * Float.random(in: 0.85...1.15),
                       r0: rad.last! * 0.9, depth: depth - 1, primary: false)
            }
        } else {
            clump(at: cur + d * c.clump.x * 0.25)
        }
    }

    private func clump(at center0: SIMD3<Float>, radii r: SIMD3<Float>? = nil, leafCount: Int? = nil, size: Float? = nil) {
        let radii = r ?? c.clump * Float.random(in: 0.88...1.15)
        // A copa começa no topo do tronco (y = 0 aqui). Um tufo baixo espalha folhas por toda a
        // sua altura para baixo e acabava formando uma moita rente ao chão, encostada no tronco.
        // Por isso o piso leva em conta o tamanho do próprio tufo.
        var center = center0
        center.y = max(center.y, radii.y * 0.85 + 0.25)
        let count = leafCount ?? c.clumpLeaves * 5 / 7
        TreeBuilder.fillEllipsoid(&leaves, center: center, radii: radii, count: count, base: base,
                                  size: size ?? c.leafSize, upBias: c.up > 0.25 ? 0.5 : 0)
        clumps.append((center, radii))
        maxY = max(maxY, center.y + radii.y * 0.8)
        maxR = max(maxR, simd_length(SIMD2(center.x, center.z)) + radii.x * 0.8)

        // salgueiro: fios de folhas pendentes
        for _ in 0..<c.strands {
            let a = Float.random(in: 0..<(2 * .pi))
            let rr = Float.random(in: 0.3...0.9) * radii.x
            let len = Float.random(in: 1.4...2.6)
            let steps = Int(len / 0.12)
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            for i in 0..<steps {
                let f = Float(i) / Float(steps)
                let rf = rr + f * 0.2
                let p = center + SIMD3<Float>(cos(a) * rf, -radii.y * 0.4 - f * len, sin(a) * rf)
                leaves.addLeaf(at: p, normal: simd_normalize(out + SIMD3(0, 0.3, 0)),
                               hint: SIMD3(out.x * 0.3, -1.4, out.z * 0.3),
                               width: 0.13, length: Float.random(in: 0.26...0.36),
                               color: TreeBuilder.leafColor(base, up: 0.2))
            }
        }
    }

    /// Pinheiro: tronco reto e galhos em coroas, mais curtos para cima, com tufos achatados.
    func pine() {
        let h: Float = 5.0
        var pts: [SIMD3<Float>] = []
        var rad: [Float] = []
        for i in 0...6 {
            let t = Float(i) / 6
            pts.append(SIMD3(0, h * t, 0))
            rad.append(0.19 * (1 - 0.85 * t))
        }
        wood.addTube(points: pts, radii: rad, sides: 8)

        let levels = 7
        for i in 0..<levels {
            let f = Float(i) / Float(levels - 1)
            let y = 0.25 + f * (h - 1.0)
            let L = 2.1 * (1 - f) + 0.4
            let n = max(4, 6 - i / 3)
            for k in 0..<n {
                let yaw = (Float(k) + Float.random(in: -0.2...0.2)) / Float(n) * 2 * .pi + Float(i) * 0.8
                let dir = simd_normalize(SIMD3<Float>(cos(yaw), -0.16, sin(yaw)))
                let len = L * Float.random(in: 0.85...1.1)
                let tip = SIMD3<Float>(0, y, 0) + dir * len
                wood.addTube(points: [SIMD3(0, y, 0), SIMD3(0, y, 0) + dir * len * 0.5, tip],
                             radii: [0.06, 0.045, 0.03], sides: 5)
                clump(at: SIMD3<Float>(0, y, 0) + dir * len * 0.62,
                      radii: SIMD3(len * 0.5, 0.3, len * 0.5), leafCount: 70 + Int(len * 40), size: 0.3)
            }
        }
        clump(at: SIMD3(0, h + 0.1, 0), radii: SIMD3(0.35, 0.6, 0.35), leafCount: 60, size: 0.28)
    }
}

/// Monta as árvores da floresta: tronco com casca, galhos, miolo de volume e folhas ao vento.
enum TreeBuilder {

    struct Built {
        let node: SCNNode
        let canopy: SCNNode
        let top: Float
        let radius: Float
        let windMaterials: [SCNMaterial]
    }

    // MARK: Texturas (geradas uma vez)

    /// Folha desenhada pixel a pixel: silhueta com borda serrilhada, nervura central,
    /// nervuras laterais e nervurinhas, mais o relevo delas (normal map). Fica quase sem cor
    /// própria porque a cor verde vem de cada árvore, pelos vértices.
    private static func leafImages() -> (color: UIImage, normal: UIImage) {
        let W = 192, H = 256
        func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
            let t = max(0, min(1, (x - e0) / (e1 - e0)))
            return t * t * (3 - 2 * t)
        }
        /// Meia-largura da folha em `t` (0 = cabo, 1 = ponta), já com o serrilhado da borda.
        func halfWidth(_ t: Float) -> Float {
            guard t > 0.02, t < 0.995 else { return 0 }
            let w = pow(sin(Float.pi * pow(t, 0.72)), 0.85) * 0.43
            return w * (1 + 0.035 * sin(t * 52))
        }
        /// Relevo: nervura central (crista), laterais saindo em diagonal e nervurinhas finas.
        func height(_ dx: Float, _ t: Float) -> Float {
            let mid = exp(-pow(dx / 0.032, 2))
            let lv = t * 8.5 - abs(dx) * 5.0
            let lat = pow(max(0, sin(lv * Float.pi)), 40) * smooth(0.04, 0.22, t)
            let fine = pow(max(0, sin((t * 27 - abs(dx) * 15) * Float.pi)), 26)
            return mid + lat * 0.55 * (1 - mid) + fine * 0.18 * (1 - mid)
        }

        var hs = [Float](repeating: 0, count: W * H)
        for y in 0..<H {
            let t = 1 - (Float(y) + 0.5) / Float(H)
            for x in 0..<W { hs[y * W + x] = height((Float(x) + 0.5) / Float(W) - 0.5, t) }
        }

        var col = [UInt8](); col.reserveCapacity(W * H * 4)
        var nor = [UInt8](); nor.reserveCapacity(W * H * 4)
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v * 255))) }

        for y in 0..<H {
            let t = 1 - (Float(y) + 0.5) / Float(H)
            let hw = halfWidth(t)
            for x in 0..<W {
                let dx = (Float(x) + 0.5) / Float(W) - 0.5
                let hh = hs[y * W + x]
                let hl = hs[y * W + max(x - 1, 0)], hr = hs[y * W + min(x + 1, W - 1)]
                let hu = hs[max(y - 1, 0) * W + x], hd = hs[min(y + 1, H - 1) * W + x]
                let n = simd_normalize(SIMD3<Float>((hl - hr) * 1.6, (hu - hd) * 1.6, 1))
                nor += [byte(n.x * 0.5 + 0.5), byte(n.y * 0.5 + 0.5), byte(n.z * 0.5 + 0.5), 255]

                // dentro da silhueta? (com a borda suavizada, para não ficar serrada)
                let d = hw - abs(dx)
                let alpha = hw <= 0 ? 0 : smooth(0, 1.6 / Float(W), d)
                let e = hw <= 0 ? 0 : max(0, min(1, d / hw))     // 0 na borda, 1 no nervo

                // luminância: ponta mais clara, nervuras claras, manchinhas
                let blot = sin(dx * 31 + t * 7) * sin(t * 23) * 0.5 + 0.5
                var L = 0.56 + 0.30 * t + 0.14 * pow(1 - e, 2)
                L += 0.22 * exp(-pow(dx / 0.032, 2)) + 0.09 * (hh - exp(-pow(dx / 0.032, 2)))
                L *= 0.95 + 0.10 * blot
                L -= 0.10 * smooth(0.55, 1.0, 1 - e)             // sombra rente à margem
                // margem levemente quente: tingida de verde, vira a borda amarelada da folha
                let warm = 0.32 * pow(1 - e, 3)
                let r = L * (1 + warm * 0.30), g = L * (1 - warm * 0.05), bl = L * (1 - warm * 0.55)
                col += [byte(r), byte(g), byte(bl), byte(alpha)]
            }
        }

        func image(_ data: [UInt8], alpha: Bool) -> UIImage {
            let provider = CGDataProvider(data: Data(data) as CFData)!
            let info: CGImageAlphaInfo = alpha ? .last : .noneSkipLast
            let cg = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
            return UIImage(cgImage: cg)
        }
        // a cor leva o alfa (é o recorte da folha); o mapa de relevo não tem alfa
        return (image(col, alpha: true), image(nor, alpha: false))
    }

    private static let leafSet = leafImages()
    static var leafTexture: UIImage { leafSet.color }
    static var leafNormal: UIImage { leafSet.normal }

    /// Altura da casca: cristas verticais retorcidas, com fendas. Repete sem emenda na horizontal.
    private static func barkHeight(_ u: Float, _ v: Float) -> Float {
        let tp = Float.pi * 2
        let warp = 0.55 * sin(tp * (v * 3 + u * 2)) + 0.3 * sin(tp * (v * 7 + u * 5 + 0.3)) + 0.15 * sin(tp * (v * 13 - u * 3))
        let ridge = abs(sin(Float.pi * (u * 12 + 0.16 * warp)))
        let fine = abs(sin(Float.pi * (u * 31 + 0.3 * warp + v * 2)))
        let plate = 0.5 + 0.5 * sin(tp * (v * 5 + 0.7 * sin(tp * u * 3)))
        return pow(ridge, 0.7) * 0.6 + fine * 0.18 + plate * 0.22
    }

    private static func barkImages() -> (color: UIImage, normal: UIImage) {
        let w = 256, h = 512
        var heights = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            heights[y * w + x] = barkHeight(Float(x) / Float(w), Float(y) / Float(h))
        } }
        func px(_ r: Float, _ g: Float, _ b: Float) -> [UInt8] {
            [UInt8(max(0, min(255, r * 255))), UInt8(max(0, min(255, g * 255))), UInt8(max(0, min(255, b * 255))), 255]
        }
        var col = [UInt8](); col.reserveCapacity(w * h * 4)
        var nor = [UInt8](); nor.reserveCapacity(w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let hh = heights[y * w + x]
            let hl = heights[y * w + (x + w - 1) % w], hr = heights[y * w + (x + 1) % w]
            let hu = heights[((y + h - 1) % h) * w + x], hd = heights[((y + 1) % h) * w + x]
            var n = SIMD3<Float>((hl - hr) * 2.2, (hu - hd) * 2.2, 1)
            n = simd_normalize(n)
            nor += px(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5)
            // cor: fendas escuras, cristas claras, manchas e pontinhos
            let blotch = 0.5 + 0.5 * sin(Float(x) * 0.09 + sin(Float(y) * 0.05) * 3)
            let k = pow(hh, 1.2)
            let noise = Float.random(in: -0.05...0.05)
            let r = (0.17 + 0.46 * k) * (0.9 + 0.2 * blotch) + noise
            let g = (0.13 + 0.36 * k) * (0.9 + 0.2 * blotch) + noise
            let b = (0.09 + 0.27 * k) * (0.92 + 0.14 * blotch) + noise
            col += px(r, g, b)
        } }
        func image(_ data: [UInt8]) -> UIImage {
            let provider = CGDataProvider(data: Data(data) as CFData)!
            let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
            return UIImage(cgImage: cg)
        }
        return (image(col), image(nor))
    }

    private static let barkSet = barkImages()
    static var barkTexture: UIImage { barkSet.color }
    static var barkNormal: UIImage { barkSet.normal }

    // MARK: Materiais

    static func leafMaterial(reach: Float) -> SCNMaterial {
        let m = SCNMaterial()
        // blinn (e não lambert) para a folha ter o brilho ceroso quando o sol bate de lado
        m.lightingModel = .blinn
        m.diffuse.contents = leafTexture
        m.diffuse.mipFilter = .linear
        m.normal.contents = leafNormal
        m.normal.mipFilter = .linear
        m.normal.intensity = 0.8
        m.specular.contents = UIColor(white: 0.22, alpha: 1)
        m.shininess = 0.35
        m.isDoubleSided = true
        m.blendMode = .replace
        m.shaderModifiers = [.geometry: Wind.leaves, .fragment: Wind.cutout]
        m.setValue(NSNumber(value: 1.0), forKey: "windStrength")
        m.setValue(NSNumber(value: reach), forKey: "windReach")
        return m
    }

    static func barkMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = barkTexture
        m.blendMode = .replace      // sempre opaco, nunca mistura com o que está atrás
        m.transparency = 1
        m.writesToDepthBuffer = true
        m.isDoubleSided = true
        m.diffuse.wrapS = .repeat
        m.diffuse.wrapT = .repeat
        m.normal.contents = barkNormal
        m.normal.wrapS = .repeat
        m.normal.wrapT = .repeat
        m.diffuse.mipFilter = .linear
        m.normal.mipFilter = .linear
        m.specular.contents = UIColor(white: 0.04, alpha: 1)
        return m
    }

    static func solid(_ c: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = c
        return m
    }

    // MARK: Cores das folhas

    fileprivate static func rgba(_ c: UIColor) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float(r), Float(g), Float(b), 1)
    }

    /// Variação natural: umas folhas mais escuras, outras mais claras ou amareladas.
    /// `shade` 0 = folha no meio da copa (escura, sem luz), 1 = folha de fora.
    fileprivate static func leafColor(_ base: SIMD4<Float>, up: Float, shade: Float = 1) -> SIMD4<Float> {
        var c = base * Float.random(in: 0.62...1.14)
        // algumas folhas novas (mais claras e amareladas), outras velhas (escuras e azuladas)
        let roll = Float.random(in: 0...1)
        if roll < 0.22 {
            c = c + (SIMD4<Float>(0.95, 1.0, 0.45, 1) - c) * Float.random(in: 0.12...0.34)
        } else if roll > 0.86 {
            c = c * SIMD4<Float>(0.72, 0.86, 0.92, 1)
        }
        c *= 1 + max(up, 0) * 0.14
        c *= 0.52 + 0.48 * shade        // sombra própria da copa
        return SIMD4(min(c.x, 1), min(c.y, 1), min(c.z, 1), 1)
    }

    // MARK: Distribuições

    private static func smoothstep01(_ x: Float) -> Float {
        let t = max(0, min(1, x))
        return t * t * (3 - 2 * t)
    }

    private static func randomDir() -> SIMD3<Float> {
        let z = Float.random(in: -1...1)
        let a = Float.random(in: 0..<(2 * .pi))
        let r = (1 - z * z).squareRoot()
        return SIMD3(r * cos(a), z, r * sin(a))
    }

    /// Folhas na casca de um elipsoide (com alguma profundidade).
    fileprivate static func fillEllipsoid(_ mesh: inout LeafMesh, center: SIMD3<Float>, radii: SIMD3<Float>,
                                      count: Int, base: SIMD4<Float>, size size0: Float, upBias: Float = 0) {
        // folhas menores e em maior número deixam a copa mais delicada
        let size = size0 * 0.84
        for _ in 0..<(count * 7 / 5) {
            var d = randomDir()
            if d.y < -0.55 { d.y *= 0.5 }   // quase nada embaixo da copa
            let r = pow(Float.random(in: 0.35...1), 0.35)
            let p = center + d * radii * r
            let n = simd_normalize(d / radii)
            let hint = SIMD3<Float>(d.x * 0.4, upBias - 0.35, d.z * 0.4)
            mesh.addLeaf(at: p, normal: n, hint: hint,
                         width: size * Float.random(in: 0.55...0.82), length: size * Float.random(in: 0.8...1.2),
                         color: leafColor(base, up: n.y, shade: smoothstep01((r - 0.55) / 0.45)))
        }
    }

    /// Tronco de garrafa: pé firme, barriga no terço de baixo e um pescoço antes dos galhos.
    private static func baobabProfile(_ t: Float) -> Float {
        let profile: [(Float, Float)] = [(0, 1.32), (0.07, 1.12), (0.18, 1.07), (0.36, 1.14),
                                         (0.58, 0.98), (0.78, 0.74), (0.92, 0.62), (1, 0.6)]
        guard let i = profile.firstIndex(where: { $0.0 >= t }), i > 0 else { return profile[0].1 }
        let a = profile[i - 1], b = profile[i]
        let k = (t - a.0) / (b.0 - a.0)
        return a.1 + (b.1 - a.1) * k * k * (3 - 2 * k)
    }

    /// Folhas escuras no meio de cada tufo: dão o volume que antes vinha de uma esfera sólida, que
    /// aparecia por entre as folhas.
    private static func fillCore(_ mesh: inout LeafMesh, center: SIMD3<Float>, radii: SIMD3<Float>,
                                 base: SIMD4<Float>, size: Float) {
        let count = min(Int(40 + 45 * radii.x * radii.y), 110)
        for _ in 0..<count {
            let d = randomDir()
            let p = center + d * radii * Float.random(in: 0.05...0.6)
            mesh.addLeaf(at: p, normal: randomDir(), hint: SIMD3(d.x * 0.4, -0.3, d.z * 0.4),
                         width: size * Float.random(in: 0.65...0.85), length: size * Float.random(in: 0.9...1.2),
                         color: leafColor(base, up: d.y * 0.5, shade: 0))
        }
    }

    // MARK: Árvore

    static func build(_ info: ForestTreeInfo) -> Built {
        let root = SCNNode()
        root.name = "memory-tree"
        root.position = SCNVector3(info.x, 0, info.z)
        root.eulerAngles.y = Float(info.seed & 255) / 255 * 2 * .pi

        let color = UIColor(hex: info.colorHex)
        var base = rgba(color)
        let bark = barkMaterial()
        let canopy = SCNNode()
        canopy.name = "canopy"

        var trunkH: Float = 2.7
        var trunkR: Float = 0.3
        var lean: Float = 0.45
        var taper: Float = 0.6
        var crown = Crown()
        var reach: Float = 0.3
        var isPine = false
        let isBaobab = info.shape == .baobab

        switch info.shape {
        case .round:
            // tronco curvo que se abre em 3 galhos mestres, cada um se dividindo em ramos com tufos de folhas
            break
        case .pine:
            isPine = true
            trunkH = 1.4; trunkR = 0.22; lean = 0; taper = 0.85
            base = rgba(color.mixed(with: .black, 0.15))
            reach = 0.22
        case .cypress:
            trunkH = 1.0; trunkR = 0.2; lean = 0.1
            crown.limbs = 7; crown.limbLength = 2.0; crown.limbTilt = 0.08...0.3; crown.limbRadius = 0.08
            crown.depth = 1; crown.childCount = 2; crown.childScale = 0.8; crown.childSpread = 0.3
            crown.side = 1; crown.up = 0.35
            crown.clump = SIMD3(0.62, 1.05, 0.62); crown.clumpLeaves = 170; crown.leafSize = 0.4
            reach = 0.18
        case .baobab:
            trunkH = 2.8; trunkR = 0.72; lean = 0.12; taper = 0.72
            crown.limbs = 6; crown.limbLength = 1.9; crown.limbTilt = 0.7...1.2; crown.limbRadius = 0.3
            crown.depth = 1; crown.childCount = 2; crown.childScale = 0.7; crown.childSpread = 0.6
            crown.side = 0; crown.up = 0.05
            crown.clump = SIMD3(1.25, 0.6, 1.25); crown.clumpLeaves = 210; crown.leafSize = 0.5
        case .willow:
            trunkH = 2.4; trunkR = 0.27; lean = 0.5
            crown.limbs = 4; crown.limbLength = 1.7; crown.limbTilt = 0.5...0.85; crown.limbRadius = 0.13
            crown.depth = 1; crown.childCount = 3; crown.childScale = 0.7; crown.childSpread = 0.7
            crown.side = 0; crown.up = 0.1; crown.droop = 0.8
            crown.clump = SIMD3(0.95, 0.6, 0.95); crown.clumpLeaves = 120; crown.leafSize = 0.42
            crown.strands = 3
            reach = 0.45
        case .acacia:
            // tronco alto e fino com copa larga e achatada, como um guarda-chuva
            trunkH = 3.0; trunkR = 0.2; lean = 0.3; taper = 0.7
            crown.limbs = 5; crown.limbLength = 2.3; crown.limbTilt = 0.3...0.55; crown.limbRadius = 0.1
            crown.depth = 1; crown.childCount = 3; crown.childScale = 0.75; crown.childSpread = 0.8
            crown.side = 0; crown.up = 0.02
            crown.clump = SIMD3(1.5, 0.32, 1.5); crown.clumpLeaves = 200; crown.leafSize = 0.4
            reach = 0.35
        }

        // tronco: curvo, afinando para cima, com a base alargada (raízes)
        let segs = 12
        let lAng = Float.random(in: 0..<(2 * .pi))
        let lDir = SIMD2<Float>(cos(lAng), sin(lAng))
        let phase = Float.random(in: 0..<(2 * .pi))
        var tPts: [SIMD3<Float>] = []
        var tRad: [Float] = []
        for i in 0...segs {
            let t = Float(i) / Float(segs)
            let wob = sin(t * .pi * 1.6 + phase) * 0.08 * lean
            tPts.append(SIMD3(lDir.x * (lean * t * t + wob), trunkH * t, lDir.y * (lean * t * t + wob)))
            tRad.append(isBaobab ? trunkR * baobabProfile(t)
                        : trunkR * (1 - (1 - taper) * t) + trunkR * 0.6 * exp(-t * 11))
        }
        var trunkMesh = TubeMesh()
        trunkMesh.addTube(points: tPts, radii: tRad, sides: 28, lobes: isBaobab ? 0.25 : 0.4,
                          folds: isBaobab ? 0.07 : 0)
        // a casca do baobá é quase lisa
        let trunkBark = isBaobab ? barkMaterial() : bark
        if isBaobab { trunkBark.normal.intensity = 0.35 }
        let trunkNode = SCNNode(geometry: trunkMesh.geometry(material: trunkBark))
        root.addChildNode(trunkNode)

        let topPt = tPts[segs]
        let trunkTan = simd_normalize(tPts[segs] - tPts[segs - 1])
        canopy.position = SCNVector3(topPt.x, topPt.y, topPt.z)

        let gen = CrownGen(crown, base: base)
        if isPine {
            gen.pine()
        } else {
            gen.limbs(trunkDir: trunkTan, topRadius: tRad[segs])
        }

        for cl in gen.clumps {
            fillCore(&gen.leaves, center: cl.center, radii: cl.radii, base: base, size: crown.leafSize)
        }

        if !gen.wood.isEmpty { canopy.addChildNode(SCNNode(geometry: gen.wood.geometry(material: bark))) }

        let leafMat = leafMaterial(reach: reach)
        if !gen.leaves.isEmpty {
            let leaves = SCNNode(geometry: gen.leaves.geometry(material: leafMat))
            leaves.name = "leaves"
            canopy.addChildNode(leaves)
        }
        root.addChildNode(canopy)

        let top = topPt.y + max(gen.maxY, 1.5)
        let radius = max(gen.maxR, 1.0)

        // balanço lento da copa inteira (as folhas têm o seu próprio, no shader)
        let amp = CGFloat.random(in: 0.015...0.03)
        let d = Double.random(in: 2.2...3.2)
        let sway = SCNAction.sequence([
            .rotateTo(x: amp * 0.5, y: 0, z: amp, duration: d, usesShortestUnitArc: true),
            .rotateTo(x: -amp * 0.5, y: 0, z: -amp, duration: d, usesShortestUnitArc: true),
        ])
        sway.timingMode = .easeInEaseOut
        canopy.runAction(.repeatForever(sway))

        addLabel(info.name, to: root, at: top)
        addRing(to: root, radius: radius)

        return Built(node: root, canopy: canopy, top: top, radius: radius, windMaterials: [leafMat])
    }

    // MARK: Arbustos

    /// Acrescenta um arbusto A UMA MALHA JÁ EXISTENTE, na posição pedida. Vários arbustos
    /// cabem assim numa geometria só (um desenho) sem precisar achatar nós depois — achatar
    /// empilhava todos eles na origem.
    static func addBush(into mesh: inout LeafMesh, at p: SIMD3<Float>, base: SIMD4<Float>, size: Float) {
        for _ in 0..<Int.random(in: 3...5) {
            let off = SIMD3<Float>(Float.random(in: -0.55...0.55), 0, Float.random(in: -0.55...0.55)) * size
            let r = size * Float.random(in: 0.38...0.6)
            let c = p + SIMD3<Float>(off.x, r * 0.72, off.z)
            // tufo um pouco mais escuro embaixo: dá volume sem precisar de miolo sólido
            fillEllipsoid(&mesh, center: c, radii: SIMD3(r, r * 0.8, r),
                          count: Int(r * r * 430), base: base, size: 0.27)
        }
    }

    /// Arbusto baixo: alguns tufos de folhas achatados sobre um miolo escuro.
    static func makeBush(base: SIMD4<Float>, size: Float, material: SCNMaterial) -> SCNNode {
        var mesh = LeafMesh()
        let node = SCNNode()
        let coreMat = solid(UIColor(red: CGFloat(base.x * 0.5), green: CGFloat(base.y * 0.5),
                                    blue: CGFloat(base.z * 0.5), alpha: 1))
        let cores = SCNNode()
        for _ in 0..<Int.random(in: 3...5) {
            let off = SIMD3<Float>(Float.random(in: -0.55...0.55), 0, Float.random(in: -0.55...0.55)) * size
            let r = size * Float.random(in: 0.38...0.6)
            let c = SIMD3<Float>(off.x, r * 0.75, off.z)
            let radii = SIMD3<Float>(r, r * 0.8, r)
            fillEllipsoid(&mesh, center: c, radii: radii, count: Int(r * r * 430), base: base, size: 0.27)
            let sp = SCNSphere(radius: 1)
            sp.segmentCount = 8
            sp.materials = [coreMat]
            let n = SCNNode(geometry: sp)
            n.position = SCNVector3(c.x, c.y, c.z)
            n.scale = SCNVector3(radii.x * 0.6, radii.y * 0.6, radii.z * 0.6)
            cores.addChildNode(n)
        }
        node.addChildNode(cores.flattenedClone())
        node.addChildNode(SCNNode(geometry: mesh.geometry(material: material)))
        return node
    }

    private static func addLabel(_ name: String, to root: SCNNode, at top: Float) {
        let text = SCNText(string: name, extrusionDepth: 0)
        text.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        text.flatness = 0.15
        let tm = SCNMaterial()
        tm.lightingModel = .constant
        tm.diffuse.contents = UIColor.white
        tm.isDoubleSided = true
        text.materials = [tm]
        let label = SCNNode(geometry: text)
        let (lo, hi) = label.boundingBox
        label.pivot = SCNMatrix4MakeTranslation((lo.x + hi.x) / 2, lo.y, 0)
        label.scale = SCNVector3(0.034, 0.034, 0.034)
        label.castsShadow = false
        let holder = SCNNode()
        holder.name = "label"
        holder.position = SCNVector3(0, top + 0.5, 0)
        holder.constraints = [SCNBillboardConstraint()]
        holder.addChildNode(label)
        root.addChildNode(holder)
    }

    private static func addRing(to root: SCNNode, radius: Float) {
        let ring = SCNTorus(ringRadius: CGFloat(radius + 0.7), pipeRadius: 0.05)
        let rm = SCNMaterial()
        rm.lightingModel = .constant
        rm.diffuse.contents = UIColor(red: 0.6, green: 1, blue: 0.55, alpha: 1)
        ring.materials = [rm]
        let ringNode = SCNNode(geometry: ring)
        ringNode.name = "ring"
        ringNode.position = SCNVector3(0, 0.06, 0)
        ringNode.castsShadow = false
        ringNode.isHidden = true
        let pulse = SCNAction.sequence([.fadeOpacity(to: 0.35, duration: 0.9), .fadeOpacity(to: 1, duration: 0.9)])
        ringNode.runAction(.repeatForever(pulse))
        root.addChildNode(ringNode)
    }
}

#endif
