import SceneKit
import UIKit
import simd

/// Gramado em ladrilhos: um punhado de ladrilhos de grama (lâminas 3D de verdade, como num
/// gramado fechado) é montado uma vez e repetido pelo chão. Como a geometria é compartilhada,
/// cobrir o campo inteiro custa quase nada de memória, e cada ladrilho troca por uma versão
/// mais simples conforme fica longe da câmera.
enum GrassField {

    /// Lado do ladrilho, em metros. Ladrilho grande = menos nós na cena = menos CPU por quadro
    /// (a mesma quantidade de grama cabe em um quarto dos desenhos).
    nonisolated private static let tileSize: Float = 8
    /// Até onde vão os ladrilhos: entram por baixo do pé da primeira cadeia de montanhas,
    /// para não sobrar nenhuma faixa de chão pelado entre o gramado e elas.
    nonisolated private static let fieldRadius: Float = 44

    // MARK: Lâmina

    nonisolated private struct Buffer {
        var pos: [SCNVector3] = []
        var nrm: [SCNVector3] = []
        var col: [SIMD4<Float>] = []
        var idx: [UInt32] = []

        mutating func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ c: SIMD3<Float>) {
            pos.append(SCNVector3(p.x, p.y, p.z))
            nrm.append(SCNVector3(n.x, n.y, n.z))
            col.append(SIMD4(c.x, c.y, c.z, 1))
        }
    }

    /// Uma lâmina: fita que afina da base até a ponta, com uma curva leve. Base verde escura,
    /// ponta verde-limão — é o que dá o brilho de grama nova vista de cima.
    /// `detail` só muda em quantos pedaços a fita é cortada (3, 2 ou 1 triângulo por lado):
    /// a quantidade de lâminas é sempre a mesma, então de longe a grama não rareia.
    nonisolated private static func addBlade(_ b: inout Buffer, at c: SIMD3<Float>, height h: Float, width w: Float,
                                             detail: Int = 2) {
        let yaw = Float.random(in: 0..<(2 * .pi))
        let dir = SIMD3<Float>(cos(yaw), 0, sin(yaw))
        let side = SIMD3<Float>(-dir.z, 0, dir.x)
        let lean = h * Float.random(in: 0.04...0.34)
        let n = simd_normalize(dir * 0.3 + SIMD3<Float>(0, 1, 0))

        let v = Float.random(in: 0.82...1.14)
        let dry = Float.random(in: 0...1) < 0.04
        let baseC = SIMD3<Float>(0.09, 0.27, 0.06) * v
        let tipC = (dry ? SIMD3<Float>(0.62, 0.70, 0.22) : SIMD3<Float>(0.46, 0.80, 0.19)) * v

        let rows: [(Float, Float)]
        switch detail {
        case 2:  rows = [(0, 1), (0.45, 0.8), (0.8, 0.44)]
        case 1:  rows = [(0, 1), (0.55, 0.62)]
        default: rows = [(0, 1)]
        }

        let i0 = UInt32(b.pos.count)
        for (t, ws) in rows {
            let p = c + dir * (lean * t * t) + SIMD3<Float>(0, h * t, 0)
            let col = baseC + (tipC - baseC) * t
            b.add(p - side * (w * ws * 0.5), n, col)
            b.add(p + side * (w * ws * 0.5), n, col)
        }
        b.add(c + dir * lean + SIMD3<Float>(0, h, 0), n, tipC)     // ponta
        for r in 0..<(rows.count - 1) {
            let a = i0 + UInt32(r * 2)
            b.idx += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
        }
        let last = i0 + UInt32((rows.count - 1) * 2)
        b.idx += [last, last + 1, last + 2]
    }

    // MARK: Ladrilho

    /// Dados crus de um ladrilho. É só aritmética: pode ser montado fora da thread principal.
    nonisolated struct TileData: Sendable {
        var pos: [SCNVector3] = []
        var nrm: [SCNVector3] = []
        var col: [SIMD4<Float>] = []
        var idx: [UInt32] = []
    }

    /// Tudo o que a grama precisa, já calculado: os ladrilhos (3 variações x 3 níveis de
    /// detalhe) e onde cada um fica. Nenhum objeto do SceneKit é criado aqui.
    nonisolated struct FieldData: Sendable {
        var variants: [[TileData]] = []
        var positions: [SIMD2<Float>] = []
    }

    nonisolated private static func tile(blades: Int, width: Float, detail: Int) -> TileData {
        var b = Buffer()
        let verts = blades * (detail * 2 + 3)
        b.pos.reserveCapacity(verts)
        b.nrm.reserveCapacity(verts)
        b.col.reserveCapacity(verts)
        b.idx.reserveCapacity(verts * 2)
        let half = tileSize * 0.5
        for _ in 0..<blades {
            let c = SIMD3<Float>(Float.random(in: -half...half), 0, Float.random(in: -half...half))
            // algumas lâminas bem mais altas: o gramado não fica com a altura toda igual
            let tall = Float.random(in: 0...1) < 0.07
            let h = tall ? Float.random(in: 0.42...0.7) : Float.random(in: 0.16...0.34)
            addBlade(&b, at: c, height: h, width: Float.random(in: 0.045...0.072) * width, detail: detail)
        }
        return TileData(pos: b.pos, nrm: b.nrm, col: b.col, idx: b.idx)
    }

    private static func geometry(_ d: TileData, _ material: SCNMaterial) -> SCNGeometry {
        let g = SCNGeometry(sources: [
            SCNGeometrySource(vertices: d.pos),
            SCNGeometrySource(normals: d.nrm),
            LeafMesh.colorSource(d.col),
            // sem uso visual: o shader da noite lê uma textura, e o SceneKit exige o atributo
            SCNGeometrySource(textureCoordinates: [CGPoint](repeating: .zero, count: d.pos.count)),
        ], elements: [SCNGeometryElement(indices: d.idx, primitiveType: .triangles)])
        g.materials = [material]
        return g
    }

    private static func material() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.diffuse.contents = UIColor.white      // a cor vem dos vértices
        m.isDoubleSided = true
        m.shaderModifiers = [.geometry: Wind.grassTiles]
        m.setValue(NSNumber(value: 1.0), forKey: "windStrength")
        return m
    }

    // MARK: Campo

    /// Ladrilhos cujo CENTRO cai no raio. Um ladrilho entra inteiro ou fica de fora, então
    /// parar no raio exato deixa a borda recortada, com pedaços de chão pelado. Por isso vai
    /// meia diagonal além: o gramado fica cheio até o raio pedido.
    nonisolated private static func tilePositions(radius: Float, step: Float) -> [SIMD2<Float>] {
        var out: [SIMD2<Float>] = []
        let reach = (radius + step * 0.7072) * (radius + step * 0.7072)
        var x = -radius - step
        while x <= radius + step {
            var z = -radius - step
            while z <= radius + step {
                if x * x + z * z <= reach { out.append(SIMD2(x, z)) }
                z += step
            }
            x += step
        }
        return out
    }

    /// Parte pesada, pura aritmética: pode rodar fora da thread principal.
    nonisolated static func buildData(radius: Float = fieldRadius) -> FieldData {
        var data = FieldData()
        // O número de lâminas NÃO muda com a distância: o que cai é só quantos triângulos cada
        // lâmina usa. Assim a grama tem sempre a mesma quantidade, de perto ou de longe. A
        // largura sobe um pouquinho ao longe só para a lâmina não sumir entre dois pixels.
        let n = 2600
        data.variants = (0..<3).map { _ in
            [tile(blades: n, width: 1, detail: 2),
             tile(blades: n, width: 1.1, detail: 1),
             tile(blades: n, width: 1.3, detail: 0)]
        }
        // a borda vai meia diagonal além do raio: sem isso sobram pedaços de chão pelado
        // onde um ladrilho ficou de fora por pouco
        data.positions = tilePositions(radius: radius, step: tileSize)
        return data
    }

    /// Monta a cena a partir dos dados. PRECISA rodar na thread principal: criar geometria,
    /// material e nós do SceneKit enquanto ele desenha quebra o renderizador (o Metal aborta
    /// com "renderPipelineState must be set").
    static func assemble(_ data: FieldData) -> SCNNode {
        let root = SCNNode()
        root.name = "grass"
        let mat = material()

        let variants: [SCNGeometry] = data.variants.compactMap { lods in
            guard let first = lods.first else { return nil }
            let g = geometry(first, mat)
            let bladeDetails = zip(lods.dropFirst(), [11, 22] as [CGFloat]).map {
                SCNLevelOfDetail(geometry: geometry($0.0, mat), worldSpaceDistance: $0.1)
            }
            // De longe, o chão já tem a textura da grama. Dispensa as lâminas 3D na vista aérea.
            g.levelsOfDetail = bladeDetails + [SCNLevelOfDetail(geometry: nil, worldSpaceDistance: 72)]
            return g
        }
        guard !variants.isEmpty else { return root }

        for p in data.positions {
            let n = SCNNode(geometry: variants.randomElement()!)
            n.position = SCNVector3(p.x, 0, p.y)
            n.eulerAngles.y = Float(Int.random(in: 0..<4)) * .pi / 2   // gira em 90°: continua encaixando
            n.castsShadow = false
            root.addChildNode(n)
        }
        return root
    }
}
