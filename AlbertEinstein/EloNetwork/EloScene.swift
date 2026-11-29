#if DEBUG
// Motor físico da rede do Elo (layout, crescimento, desembaraço e câmera).
import Foundation
import CoreGraphics
import simd

/// Tipo de ligação entre duas fotos.
nonisolated enum LinkKind: Int, Codable, CaseIterable {
    /// Foto juntada a outra pela pessoa (ramo da árvore / núcleo).
    case tree = 0
    /// A mesma pessoa aparece nas duas fotos.
    case person = 1
    /// As duas são paisagens.
    case landscape = 2
    /// Mesmo contexto: mesmo momento, mesmo lugar ou mesma cena.
    case context = 3
    /// Ligação fraca: só mantém a rede inteira conectada quando a foto não tem relação real com as outras.
    case loose = 4

    /// Relação de verdade (pessoa, paisagem ou contexto): brilha mais.
    var isReal: Bool { self == .person || self == .landscape || self == .context }

    var title: String {
        switch self {
        case .tree: "Ramo"
        case .person: "Mesma pessoa"
        case .landscape: "Paisagem"
        case .context: "Mesmo contexto"
        case .loose: "Ligação"
        }
    }

    /// Cor do fluxo de partículas (mesma do shader).
    var hex: UInt32 {
        switch self {
        case .tree: 0x8FE070
        case .person, .landscape, .context: 0xB8FF9A   // relação real: verde mais claro e brilhante
        case .loose: 0x6CC654
        }
    }
}

/// Ligação entre dois nós (a → b). As partículas correm de a para b.
nonisolated struct MemoryLink {
    let a: Int
    let b: Int
    let kind: LinkKind
    var strength: Float
    let bend: Float
    var growth: Float
    let growthTime: Float

    init(a: Int, b: Int, kind: LinkKind, strength: Float = 1, bend: Float = Float.random(in: -1...1), growth: Float = 0) {
        self.a = a
        self.b = b
        self.kind = kind
        self.strength = strength
        self.bend = bend
        self.growth = growth
        self.growthTime = Float.random(in: 1.2...2.6)
    }
}

nonisolated final class MemoryNode: Identifiable {
    let id: Int
    let parent: Int?
    /// Foto do núcleo (maior, fixa no centro). Uma rede pode não ter núcleo.
    let isCore: Bool
    /// Foto da Galeria (`localIdentifier`); nil na árvore e nas pessoas.
    let photoID: String?
    let depth: Int
    let radius: Float
    let restLength: Float
    /// Curvatura da hifa que chega neste nó, em [-1, 1].
    let bend: Float
    var pos: SIMD2<Float>
    var children: [Int] = []
    /// Quanto da hifa de entrada já cresceu (0...1).
    var growth: Float
    /// Quanto tempo esta hifa leva para crescer (sorteado: umas brotam rápido, outras devagar).
    let growthTime: Float = Float.random(in: 0.9...2.8)
    /// Aparição da foto (0...1), começa quando a hifa está quase chegando.
    var appear: Float = 0
    /// Foto ainda escondida: só nasce depois de a rede ser organizada (infinito = aguardando).
    var revealAfter: Float = 0
    /// Quando esta foto começa a se recolher para a árvore (ao trocar de rede).
    var retractAt: Float = .infinity
    /// Nó de onde a ligação desta foto "nasce" (fotos sem ramo de árvore).
    var via: Int?
    /// Lugar para onde o desembaraço está levando esta foto (desliza até lá).
    var target: SIMD2<Float>?
    /// Posicionada à mão pela pessoa: o layout automático não mexe nela.
    var pinned = false
    /// Foco: este nó é uma pessoa (bolinha), não uma foto.
    var person: FocusPerson?
    /// Foco: espera extra antes de aparecer quando o nó entra (a foto nasce depois do ramo).
    var revealDelay: Float = 0
    /// Foco: quanto o nó sumiu (0 = visível, 1 = sumiu) e para onde vai.
    /// Some no lugar, esmaecendo — não recolhe para a árvore.
    var hide: Float = 0
    var hideTarget: Float = 0

    init(id: Int, parent: Int?, photoID: String? = nil, depth: Int, pos: SIMD2<Float>,
         isCore: Bool = false, restLength: Float? = nil, bend: Float? = nil, radius: Float? = nil) {
        self.id = id
        self.parent = parent
        self.isCore = isCore
        self.photoID = photoID
        self.depth = depth
        self.pos = pos
        self.radius = radius ?? (isCore ? 20 : 11)
        // comprimento sorteado em uma faixa larga: hifas curtas e longas convivem
        self.restLength = restLength ?? (parent == nil ? 0 : Float.random(in: 95...260))
        self.bend = bend ?? Float.random(in: -1...1)
        self.growth = parent == nil ? 1 : 0
    }
}

/// Estado da rede: nós, layout orgânico e câmera. Tudo em pontos, y para baixo,
/// no mesmo sistema usado pelos shaders e pela camada de fotos do SwiftUI.
/// Avisa a camada de bolinhas e fotos quando o desenho dela muda, e só então.
@Observable
nonisolated final class EloRedraw {
    var stamp = 0
}

nonisolated final class MemoryScene {
    static let maxNodes = 120
    private(set) var nodes: [MemoryNode] = []
    /// Todas as ligações: ramos (pai → filho) e relações encontradas entre as fotos.
    private(set) var links: [MemoryLink] = []
    /// A rede tem raiz (nó 0)? Agora sempre: a raiz é a árvore.
    private(set) var hasCore = true
    var selectedID: Int?

    var cam = SIMD2<Float>.zero
    var zoom: Float = 1
    var viewSize = SIMD2<Float>(393, 852)
    var autoFit = true
    /// Rede vista sobre a árvore: o enquadramento automático mantém o núcleo no centro da tela
    /// (é onde a árvore está), em vez de centralizar a caixa da rede.
    var anchorCore = false
    /// O próximo enquadramento vai direto ao alvo, sem deslizar.
    var snapFit = false
    var insetTop: Float = 84
    var insetBottom: Float = 96

    // Foco
    /// Nós cujas ligações ficam escuras (pessoas não escolhidas).
    var dimmedNodes: Set<Int> = []
    /// Só estes soltam partículas em volta: os que fazem parte da seleção.
    var auraNodes: Set<Int> = []
    /// Fotos da pessoa tocada: as linhas delas acendem e as outras apagam. Vazio: tudo igual.
    var litPhotoNodes: Set<Int> = []
    /// Opacidade da árvore no centro (fica transparente no foco). Desliza até o alvo.
    private(set) var treeAlpha: Float = 1
    var treeAlphaTarget: Float = 1
    /// Foco: quanto (em pontos de tela) o núcleo sobe acima do meio da tela, para a rede caber
    /// entre o topo e os controles de baixo. A câmera desliza até lá (a árvore vai junto).
    var coreLift: Float = 0
    /// Largura (pontos de tela) coberta por controles do lado direito (iPhone deitado): o enquadramento
    /// usa só o espaço à esquerda, e o núcleo (a árvore) fica no meio desse espaço.
    var insetRight: Float = 0

    private(set) var time: Float = 0
    private var lastTangleCheck: Float = 0

    // MARK: Foco

    /// Monta uma rede pronta a partir de nós e ligações quaisquer (o nó 0 é a árvore).
    /// Os filhos e os ramos (pai → filho) saem do `parent` de cada nó; `extra` são as outras ligações.
    func loadGraph(_ newNodes: [MemoryNode], extra: [MemoryLink]) {
        nodes = newNodes
        links = []
        hasCore = true
        for n in nodes {
            n.growth = 1
            n.appear = 1
            if let p = n.parent, nodes.indices.contains(p) {
                nodes[p].children.append(n.id)
                links.append(MemoryLink(a: p, b: n.id, kind: .tree, bend: n.bend, growth: 1))
            }
        }
        for l in extra where nodes.indices.contains(l.a) && nodes.indices.contains(l.b) {
            var l = l
            l.growth = 1
            links.append(l)
        }
        selectedID = nil
        litPhotoNodes = []
        cam = .zero
        zoom = 1
        autoFit = true
        invalidateRealLinks()
    }

    /// Acrescenta nós e ligações a uma rede já na tela: as ligações crescem e cada nó aparece
    /// depois do seu `revealDelay` (nada recolhe).
    func appendGraph(_ newNodes: [MemoryNode], links newLinks: [MemoryLink]) {
        untangleLeft = 2
        wake()
        for n in newNodes {
            n.appear = 0
            n.revealAfter = time + n.revealDelay
            nodes.append(n)
            if let p = n.parent, nodes.indices.contains(p) {
                // foto com ramo próprio: o ramo cresce do pai até ela
                n.growth = 0
                nodes[p].children.append(n.id)
                links.append(MemoryLink(a: p, b: n.id, kind: .tree, bend: n.bend, growth: 0))
            } else {
                n.growth = 1
            }
        }
        for var l in newLinks where nodes.indices.contains(l.a) && nodes.indices.contains(l.b) {
            l.growth = 0
            links.append(l)
        }
        invalidateRealLinks()
    }

    /// Volta a rede ao tamanho de antes (tira o que `appendGraph` pôs).
    func trimGraph(nodes nodeCount: Int, links linkCount: Int) {
        untangleLeft = 2
        wake()
        if nodes.count > nodeCount { nodes.removeLast(nodes.count - nodeCount) }
        if links.count > linkCount { links.removeLast(links.count - linkCount) }
        for n in nodes { n.children.removeAll { $0 >= nodeCount } }
        if let s = selectedID, s >= nodeCount { selectedID = nil }
        invalidateRealLinks()
    }

    /// Assenta o layout de uma vez (sem animação), antes de a rede nascer.
    func settle(steps: Int = 260) {
        guard nodes.count > 1 else { return }
        var P = nodes.map(\.pos)
        let radius = nodes.map(\.radius)
        let rest = nodes.map { $0.restLength * 1 }
        let movable = nodes.map { !$0.pinned }
        for _ in 0..<steps {
            Self.relaxStep(&P, radius: radius, rest: rest, movable: movable, links: links, hasCore: hasCore, dt: 1.0 / 30)
        }
        for n in nodes { n.pos = P[n.id] }
    }

    private var realLinkCache: [Int] = []
    private var realLinkStamp = -1

    /// Quantas relações reais a foto tem (0 = só ligações fracas).
    /// Vale uma tabela: isto é consultado para cada foto a cada quadro, e varrer todas as
    /// ligações a cada consulta custava nós x ligações de trabalho por quadro.
    func realLinkCount(_ nodeID: Int) -> Int {
        let stamp = links.count &* 1000 &+ nodes.count
        if realLinkStamp != stamp {
            realLinkCache = [Int](repeating: 0, count: nodes.count)
            for l in links where l.kind.isReal {
                if realLinkCache.indices.contains(l.a) { realLinkCache[l.a] += 1 }
                if realLinkCache.indices.contains(l.b) { realLinkCache[l.b] += 1 }
            }
            realLinkStamp = stamp
        }
        return realLinkCache.indices.contains(nodeID) ? realLinkCache[nodeID] : 0
    }

    /// Chamar quando as ligações mudam de tipo sem mudar de número.
    private func invalidateRealLinks() { realLinkStamp = -1 }

    /// Lugar livre perto das outras fotos (rede sem núcleo).
    func replayGrowth(after delay: Float) {
        guard !nodes.isEmpty, nodes.allSatisfy({ $0.revealAfter != .infinity }) else { return }
        untangleLeft = 2
        wake()
        retractEnd = nil
        retractDone = nil
        restoreRetracted()
        for n in nodes { n.retractAt = .infinity }
        let t0 = time + delay
        var start = [Float](repeating: -1, count: nodes.count)

        // ramos: o filho começa quando a hifa do pai está quase chegando
        var queue: [Int] = []
        for n in nodes where n.parent == nil {
            start[n.id] = t0
            queue.append(n.id)
        }
        var qi = 0
        while qi < queue.count {
            let cur = queue[qi]; qi += 1
            let p = nodes[cur]
            let lead: Float = p.parent == nil ? 0.35 : p.growthTime * 0.8
            for c in p.children where start[c] < 0 {
                start[c] = start[cur] + lead + Float.random(in: 0...0.25)
                queue.append(c)
            }
        }
        // fotos soltas (rede sem núcleo): nascem pelas relações, a partir da mais central
        if !hasCore {
            var adj = [[Int]](repeating: [], count: nodes.count)
            for l in links { adj[l.a].append(l.b); adj[l.b].append(l.a) }
            let mid = nodes.reduce(SIMD2<Float>.zero) { $0 + $1.pos } / Float(nodes.count)
            let order = nodes.indices.sorted { simd_distance(nodes[$0].pos, mid) < simd_distance(nodes[$1].pos, mid) }
            var seen = Set<Int>()
            var hop: [Int: Int] = [:]
            for root in order where !seen.contains(root) {
                seen.insert(root); hop[root] = 0
                var q = [root]; var i = 0
                while i < q.count {
                    let cur = q[i]; i += 1
                    for nb in adj[cur] where !seen.contains(nb) {
                        seen.insert(nb); hop[nb] = (hop[cur] ?? 0) + 1
                        nodes[nb].via = cur
                        q.append(nb)
                    }
                }
            }
            for n in nodes { start[n.id] = t0 + Float(hop[n.id] ?? 0) * 0.55 }
        }

        for n in nodes {
            n.revealAfter = (start[n.id] >= 0 ? start[n.id] : t0) + n.revealDelay
            n.appear = 0
            if n.parent != nil { n.growth = 0 }
        }
        for i in links.indices { links[i].growth = 0 }
    }

    /// Recolhe a rede para dentro da árvore. Primeiro somem as relações entre as fotos; depois,
    /// das pontas para a raiz, cada ramo encurta e a foto/pessoa desliza por ele até o pai, até
    /// tudo chegar na árvore do centro; por último a luz da árvore apaga. A câmera fica parada,
    /// para a rede não sair do lugar enquanto recolhe. `done` roda quando acaba.
    func retract(done: @escaping () -> Void) {
        untangleLeft = 2
        wake()
        autoFit = false
        restoreRetracted()
        retractFrom = nodes.map(\.pos)
        retractStart = time
        let maxDepth = nodes.map(\.depth).max() ?? 0
        let t0 = time + Self.relationFade
        for n in nodes {
            if n.revealAfter == .infinity { n.revealAfter = 0 }
            n.target = nil
            n.retractAt = isRoot(n) ? .infinity : t0 + Float(maxDepth - n.depth) * Self.levelStep
        }
        let coreAt = t0 + Float(maxDepth) * Self.levelStep + Self.travel * 0.85
        if hasCore, nodes.indices.contains(0) { nodes[0].retractAt = coreAt }
        retractEnd = coreAt + Self.coreFade
        retractDone = done
    }

    private static let relationFade: Float = 0.3   // relações entre fotos somem primeiro
    private static let levelStep: Float = 0.3      // cada nível começa a recolher depois do de fora
    private static let travel: Float = 0.7         // quanto um ramo leva para encurtar até o pai
    private static let coreFade: Float = 0.45      // a luz da árvore apaga por último

    private var retractEnd: Float?
    private var retractDone: (() -> Void)?
    /// Onde cada nó estava quando a rede começou a recolher (para voltar ao renascer e ao salvar).
    private var retractFrom: [SIMD2<Float>] = []
    var isRetracting: Bool { retractEnd != nil }

    /// Nada se movendo nem aparecendo: dá para desenhar a cena menos vezes.
    var isResting: Bool {
        asleep && retractEnd == nil && treeAlpha == treeAlphaTarget
            && nodes.allSatisfy { $0.hide == $0.hideTarget && $0.appear >= 1 }
    }

    let redraw = EloRedraw()
    private var retractStart: Float = 0
    /// Brilho da nuvem em volta das fotos/pessoas: 1 normalmente; ao recolher, apaga rápido.
    var auraLevel: Float {
        guard retractEnd != nil else { return 1 }
        return max(0, 1 - (time - retractStart) / Self.relationFade)
    }

    private func isRoot(_ n: MemoryNode) -> Bool { hasCore && n.id == 0 }

    /// A rede recolhida volta para onde estava (antes de renascer).
    private func restoreRetracted() {
        guard retractFrom.count == nodes.count else { retractFrom = []; return }
        for n in nodes { n.pos = retractFrom[n.id] }
        retractFrom = []
    }

    private func stepRetract(_ dt: Float) {
        // relações entre as fotos somem logo no começo
        for i in links.indices where links[i].kind != .tree {
            links[i].growth = max(0, links[i].growth - dt / Self.relationFade)
        }
        if retractFrom.count != nodes.count { retractFrom = nodes.map(\.pos) }
        let centroid = retractFrom.reduce(SIMD2<Float>.zero, +) / Float(max(retractFrom.count, 1))
        // dos mais rasos para os mais fundos: o filho acompanha o pai, se o pai já estiver andando
        for n in nodes.sorted(by: { $0.depth < $1.depth }) where !isRoot(n) {
            if time >= n.retractAt { n.growth = max(0, n.growth - dt / Self.travel) }
            let e = n.growth * n.growth * (3 - 2 * n.growth)          // suave no começo e no fim
            let anchor: SIMD2<Float>
            let anchorFrom: SIMD2<Float>
            if let p = n.parent, nodes.indices.contains(p) {
                anchor = nodes[p].pos; anchorFrom = retractFrom[p]
            } else if hasCore {
                anchor = nodes[0].pos; anchorFrom = retractFrom[0]
            } else {
                anchor = centroid; anchorFrom = centroid
            }
            n.pos = anchor + (retractFrom[n.id] - anchorFrom) * e
            // a foto/pessoa segue visível enquanto anda e só apaga perto de chegar
            n.appear = min(n.appear, e / 0.3)
        }
        // o ramo vai junto com a ponta (a linha encurta porque a ponta anda)
        for i in links.indices where links[i].kind == .tree { links[i].growth = 1 }
        // por último a árvore do centro apaga
        if hasCore, nodes.indices.contains(0), time >= nodes[0].retractAt {
            nodes[0].appear = max(0, nodes[0].appear - dt / Self.coreFade)
        }
        if let end = retractEnd, time >= end {
            retractEnd = nil
            let done = retractDone
            retractDone = nil
            done?()
        }
    }

    // MARK: Passo de simulação

    func update(dt: Float) {
        time += dt
        // Foco: nós esmaecem / voltam no lugar, e a árvore fica transparente / volta
        for n in nodes where n.hide != n.hideTarget {
            let step = dt / 0.7
            n.hide = n.hide < n.hideTarget ? min(n.hideTarget, n.hide + step) : max(n.hideTarget, n.hide - step)
        }
        if treeAlpha != treeAlphaTarget {
            let step = dt / 0.8
            treeAlpha = treeAlpha < treeAlphaTarget ? min(treeAlphaTarget, treeAlpha + step) : max(treeAlphaTarget, treeAlpha - step)
        }
        if retractEnd != nil {
            stepRetract(dt)
            updateCamera(dt)
            return
        }
        for n in nodes {
            if time < n.revealAfter { continue }          // ainda escondida: espera a vez de nascer
            if n.parent != nil { n.growth = min(1, n.growth + dt / n.growthTime) }
            let start: Float = n.parent == nil ? 0 : 0.8
            var ready = n.growth >= start
            // foto sem ramo: só aparece quando a ligação que a traz já chegou nela
            if n.parent == nil, let v = n.via, let g = linkGrowth(v, n.id) { ready = g >= 0.8 }
            if ready { n.appear = min(1, n.appear + dt / 0.55) }
        }
        for i in links.indices where links[i].growth < 1 {
            if links[i].kind == .tree {
                links[i].growth = nodes[links[i].b].growth
            } else if canGrow(links[i]) {
                links[i].growth = min(1, links[i].growth + dt / links[i].growthTime)
            }
        }
        stepLayout(dt)
        updateCamera(dt)
    }

    // MARK: Layout dorme quando assenta

    /// Com a rede assentada o layout para de rodar (antes simulava O(n²) em todo quadro, para sempre,
    /// e as fotos nunca paravam de se mexer). Acorda ao arrastar, adicionar fotos ou mudar relações.
    private var asleep = false
    private var restTime: Float = 0
    /// Rede cheia pode tremer sem nunca ficar abaixo de `sleepSpeed`: depois disto dorme assim mesmo.
    private var settleTime: Float = 0
    private let settleLimit: Float = 8
    private let sleepSpeed: Float = 6        // pontos/s: abaixo disso conta como parado
    private let sleepAfter: Float = 0.6      // segundos parado até dormir

    func wake() {
        asleep = false
        restTime = 0
        settleTime = 0
    }

    /// Nada nascendo, crescendo, deslizando ou sendo arrastado.
    private var isQuiescent: Bool {
        draggingID == nil
            && nodes.allSatisfy { $0.target == nil && $0.revealAfter != .infinity && $0.appear >= 1 }
            && links.allSatisfy { $0.growth >= 1 }
    }

    private func stepLayout(_ dt: Float) {
        // com tudo em lugar marcado (pessoas e fotos) não há o que simular, só deslizar até lá
        let free = nodes.contains { !$0.pinned && !$0.isCore }
        guard isQuiescent else {
            wake()
            if free { relax(dt) }
            glideToTargets(dt)
            return
        }
        if asleep { return }
        guard free else {
            asleep = true
            return
        }
        let speed = relax(dt)
        restTime = speed < sleepSpeed ? restTime + dt : 0
        settleTime += dt
        if restTime >= sleepAfter || settleTime >= settleLimit {
            asleep = true
            lastTangleCheck = time
            checkTangles()          // uma última verificação ao assentar
        }
    }

    // MARK: Mover fotos à mão

    /// Foto sendo arrastada agora (nil = nenhuma).
    private(set) var draggingID: Int?
    private var dragStart: SIMD2<Float> = .zero

    func beginDrag(_ id: Int) {
        wake()
        guard nodes.indices.contains(id), !(hasCore && id == 0) else { return }
        draggingID = id
        dragStart = nodes[id].pos
        nodes[id].target = nil
        nodes[id].pinned = true
        autoFit = false
    }

    /// `translation`: deslocamento do dedo em pontos de tela desde o início do arrasto.
    func drag(_ id: Int, translation: SIMD2<Float>) {
        guard draggingID == id, nodes.indices.contains(id), zoom > 0.01 else { return }
        wake()
        nodes[id].pos = dragStart + translation / zoom
    }

    func endDrag() {
        guard draggingID != nil else { return }
        draggingID = nil
        untangleLeft = 2
        wake()
    }

    /// Solta todas as fotos fixadas à mão (o layout automático volta a organizá-las).
    func unpinAll() {
        for n in nodes { n.pinned = false }
        wake()
    }

    // MARK: Desembaraçar

    private static let clearance: Float = 26        // distância mínima entre uma foto e uma ligação que não é dela
    private static let minGap: Float = 58           // distância mínima entre duas fotos

    private static func segmentsCross(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) -> Bool {
        func cr(_ u: SIMD2<Float>, _ v: SIMD2<Float>) -> Float { u.x * v.y - u.y * v.x }
        let ab = b - a, cd = d - c
        return cr(ab, c - a) * cr(ab, d - a) < 0 && cr(cd, a - c) * cr(cd, b - c) < 0
    }

    private static func pointSegmentDistance(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let t = min(max(simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-4), 0), 1)
        return simd_distance(p, a + ab * t)
    }

    /// Problemas no desenho: ligações que se cruzam e fotos paradas em cima de uma ligação.
    private static func tangles(_ P: [SIMD2<Float>], links: [MemoryLink]) -> (crossings: [(Int, Int)], onLink: [(node: Int, link: Int)]) {
        var cross: [(Int, Int)] = []
        var onLink: [(Int, Int)] = []
        for i in 0..<links.count {
            let l1 = links[i]
            for j in (i + 1)..<max(links.count, i + 1) {
                let l2 = links[j]
                if l1.a == l2.a || l1.a == l2.b || l1.b == l2.a || l1.b == l2.b { continue }
                if segmentsCross(P[l1.a], P[l1.b], P[l2.a], P[l2.b]) { cross.append((i, j)) }
            }
            for n in 0..<P.count where n != l1.a && n != l1.b {
                if pointSegmentDistance(P[n], P[l1.a], P[l1.b]) < clearance { onLink.append((n, i)) }
            }
        }
        return (cross, onLink)
    }

    private static func tangleScore(_ P: [SIMD2<Float>], links: [MemoryLink]) -> Int {
        let t = tangles(P, links: links)
        return t.crossings.count + t.onLink.count
    }

    /// Procura posições sem cruzamentos: reflete ou troca fotos, só aceitando o que melhora.
    /// Devolve nil se já está limpo (ou se não achou melhora).
    func untangledPositions() -> [SIMD2<Float>]? {
        Self.untangle(nodes.map(\.pos), links: links, pinned: nodes.map(\.pinned), hasCore: hasCore)
    }

    /// Versão pura (sem tocar no modelo): pode rodar em qualquer thread.
    static func untangle(_ start0: [SIMD2<Float>], links: [MemoryLink], pinned: [Bool], hasCore: Bool) -> [SIMD2<Float>]? {
        guard links.count > 1 else { return nil }
        var P = start0
        var score = tangleScore(P, links: links)
        guard score > 0 else { return nil }
        let start = score

        func free(_ id: Int) -> Bool { !(hasCore && id == 0) && !pinned[id] }
        func spacingOK(_ P: [SIMD2<Float>], _ id: Int) -> Bool {
            for k in 0..<P.count where k != id && simd_distance(P[k], P[id]) < minGap { return false }
            return true
        }

        for _ in 0..<80 where score > 0 {
            let t = tangles(P, links: links)
            var moved = false
            // cada problema: [(foto a mover, linha de referência a, linha de referência b)]
            var jobs: [(node: Int, a: Int, b: Int)] = []
            for (i, j) in t.crossings {
                let l1 = links[i], l2 = links[j]
                for n in [l2.a, l2.b] { jobs.append((n, l1.a, l1.b)) }
                for n in [l1.a, l1.b] { jobs.append((n, l2.a, l2.b)) }
            }
            for (n, li) in t.onLink { jobs.append((n, links[li].a, links[li].b)) }
            jobs.shuffle()
            for job in jobs.prefix(24) where free(job.node) {
                let a = P[job.a], b = P[job.b], p = P[job.node]
                let ab = b - a
                let len = max(simd_length(ab), 1)
                let nrm = SIMD2<Float>(-ab.y, ab.x) / len
                let side = simd_dot(p - a, nrm)
                // reflexo para o outro lado da linha, com folga
                let target = p - nrm * (side + (side >= 0 ? -1 : 1) * (clearance + 24))
                var candidates: [(Int, SIMD2<Float>)] = [(job.node, target)]
                // ou trocar de lugar com a ponta de uma das ligações da linha de referência
                for other in [job.a, job.b] where free(other) && other != job.node { candidates.append((other, p)) }
                for (id, pos) in candidates {
                    var Q = P
                    if id != job.node {
                        // troca: job.node vai para o lugar de `id`
                        Q[job.node] = P[id]
                        Q[id] = p
                    } else {
                        Q[id] = pos
                    }
                    guard spacingOK(Q, job.node), spacingOK(Q, id) else { continue }
                    let q = tangleScore(Q, links: links)
                    if q < score { P = Q; score = q; moved = true; break }
                }
                if moved { break }
            }
            if !moved { break }
        }
        return score < start ? P : nil
    }

    /// Desliza as fotos para o lugar desembaraçado.
    private func glideToTargets(_ dt: Float) {
        for n in nodes {
            guard let t = n.target else { continue }
            let d = t - n.pos
            if simd_length(d) < 1.5 { n.pos = t; n.target = nil; continue }
            n.pos += d * min(1, dt * 5)
        }
    }

    /// De tempos em tempos: se a rede (parada) ficou emaranhada, manda as fotos para onde desembaraçam.
    private var checkingTangles = false
    /// Numa rede cheia sempre sobra algum cruzamento: sem limite ela se mexia para sempre.
    private var untangleLeft = 2

    private func checkTangles() {
        guard !checkingTangles, untangleLeft > 0, nodes.count > 3, nodes.allSatisfy({ $0.target == nil }),
              nodes.allSatisfy({ $0.revealAfter != .infinity }) else { return }
        checkingTangles = true
        let P = nodes.map(\.pos), pinned = nodes.map(\.pinned), links = self.links, hasCore = self.hasCore
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fixed = Self.untangle(P, links: links, pinned: pinned, hasCore: hasCore)
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingTangles = false
                guard let fixed, self.nodes.count == fixed.count else { return }
                self.untangleLeft -= 1
                for n in self.nodes where !n.pinned && simd_distance(fixed[n.id], n.pos) > 1 { n.target = fixed[n.id] }
                self.wake()
            }
        }
    }

    private func linkGrowth(_ a: Int, _ b: Int) -> Float? {
        links.first(where: { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) })?.growth
    }

    /// A ligação cresce quando as duas pontas já existem ou quando uma é a foto que está nascendo por ela.
    private func canGrow(_ l: MemoryLink) -> Bool {
        let a = nodes[l.a], b = nodes[l.b]
        func ready(_ x: MemoryNode, _ y: MemoryNode) -> Bool {
            x.appear > 0.6 || (x.via == y.id && time >= x.revealAfter)
        }
        return ready(a, b) && ready(b, a)
    }

    /// Layout por forças (repulsão entre nós + molas pai-filho), com núcleo fixo.
    @discardableResult
    private func relax(_ dt: Float) -> Float {
        var P = nodes.map(\.pos)
        let speed = Self.relaxStep(&P, radius: nodes.map(\.radius), rest: nodes.map { $0.restLength * 1 },
                       movable: nodes.map { $0.target == nil && !$0.pinned },
                       links: links, hasCore: hasCore, dt: dt)
        for i in nodes.indices where P[i] != nodes[i].pos { nodes[i].pos = P[i] }
        return speed
    }

    /// Um passo do layout sobre arrays (sem ARC nem objetos): serve ao quadro e ao assentamento.
    @discardableResult
    private static func relaxStep(_ P: inout [SIMD2<Float>], radius: [Float], rest: [Float], movable: [Bool],
                                  links: [MemoryLink], hasCore: Bool, dt: Float) -> Float {
        let count = P.count
        guard count > 1 else {
            if count == 1, !hasCore {
                let v = -P[0] * min(1, dt * 2)
                P[0] += v
                return simd_length(v) / max(dt, 0.001)
            }
            return 0
        }
        var disp = [SIMD2<Float>](repeating: .zero, count: count)

        for i in 0..<count {
            for j in (i + 1)..<count {
                var d = P[i] - P[j]
                var dist = simd_length(d)
                if dist < 0.01 {
                    d = SIMD2<Float>(Float.random(in: -1...1), Float.random(in: -1...1))
                    dist = max(simd_length(d), 0.01)
                }
                guard dist < 360 else { continue }
                let minDist = radius[i] + radius[j] + 70
                // repulsão mais fraca: evita sobreposição sem forçar a simetria
                var push = min(3200 / max(dist, 30), 120)
                if dist < minDist { push *= 2 }
                let f = d / dist * push
                disp[i] += f
                disp[j] -= f
            }
        }

        for l in links {
            let d = P[l.b] - P[l.a]
            let dist = max(simd_length(d), 0.01)
            // ramos: comprimento sorteado; relações: puxam as fotos para perto, sem colar
            let restLen: Float = l.kind == .tree ? rest[l.b] : 150
            let k: Float = l.kind == .tree ? 2.4 : 0.9 * l.strength * l.growth
            let f = d / dist * (-(dist - restLen) * k)
            disp[l.b] += f
            disp[l.a] -= f
        }

        if hasCore {
            disp[0] = .zero
        } else {
            // sem núcleo: gravidade leve para o centro, para fotos soltas não fugirem
            for i in 0..<count { disp[i] -= P[i] * 0.12 }
        }
        var fastest: Float = 0
        for i in (hasCore ? 1 : 0)..<count where movable[i] {
            var v = disp[i]
            let sp = simd_length(v)
            if sp > 150 { v *= 150 / sp }
            fastest = max(fastest, min(sp, 150))
            P[i] += v * dt
        }
        return fastest
    }

    private func updateCamera(_ dt: Float) {
        guard autoFit, !nodes.isEmpty else { return }
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for n in nodes {
            let r = n.radius + 60
            lo = simd_min(lo, n.pos - r)
            hi = simd_max(hi, n.pos + r)
        }
        let size = hi - lo
        let availW = max(viewSize.x - 32 - insetRight, 100)
        let sideOffset = insetRight / 2     // centro do espaço livre: à esquerda do meio da tela
        let availH = max(viewSize.y - insetTop - insetBottom, 100)
        let fit = min(availW / max(size.x, 1), availH / max(size.y, 1))
        guard fit.isFinite else { return }
        var targetZoom = min(max(fit, Self.minZoom), 1.25)

        let targetCam: SIMD2<Float>
        if anchorCore, hasCore {
            // núcleo no centro exato da tela: a caixa vira simétrica em volta dele
            let core = nodes[0].pos
            let half = simd_max(core - lo, hi - core)
            // com o núcleo levantado, a área útil é a de entre o topo e os controles de baixo
            let availH2 = coreLift > 0 ? max(viewSize.y - insetTop - insetBottom, 100)
                                       : max(viewSize.y - 2 * max(insetTop, insetBottom), 100)
            let fit2 = min(availW / max(half.x * 2, 1), availH2 / max(half.y * 2, 1))
            guard fit2.isFinite else { return }
            targetZoom = min(max(fit2, Self.minZoom), 1.25)
            targetCam = core + SIMD2<Float>(sideOffset / targetZoom, coreLift / targetZoom)
        } else {
            let center = (lo + hi) * 0.5
            let areaCenterY = insetTop + availH * 0.5
            let screenOffset = SIMD2<Float>(-sideOffset, areaCenterY - viewSize.y * 0.5)
            targetCam = center - screenOffset / targetZoom
        }

        let k = snapFit ? 1 : 1 - exp(-dt * 3.2)
        snapFit = false
        zoom += (targetZoom - zoom) * k
        cam += (targetCam - cam) * k
    }

    /// Muda quando algo que as bolinhas e fotos mostram muda (posição na tela com meio ponto
    /// de precisão, surgimento, toque). Parado, a camada por cima não precisa ser redesenhada.
    var drawStamp: Int {
        var h = Hasher()
        h.combine(nodes.count)
        h.combine(selectedID)
        h.combine(compact)
        h.combine(Int((zoom * 500).rounded()))
        h.combine(viewSize.x)
        h.combine(viewSize.y)
        for n in nodes {
            let p = screenPoint(n.pos)
            h.combine(Int((p.x * 2).rounded()))
            h.combine(Int((p.y * 2).rounded()))
            h.combine(Int(n.appear * 100))
            h.combine(Int(n.hide * 100))
        }
        return h.finalize()
    }

    /// O quanto dá para afastar: o bastante para caber os anéis de uma rede com 60 pessoas.
    static let minZoom: Float = 0.08

    // MARK: Visão de longe

    /// Afastado a ponto de os nós se amontoarem: viram pontos, e as linhas voltam a aparecer.
    private(set) var compact = false
    /// Zoom e posições da última medida: com tudo parado não se mede de novo.
    private var compactMeasured = 0

    /// Mede o amontoado que haveria com os nós em tamanho normal (cerca de 30 pt na tela). Entra
    /// com um quarto deles encostados e só sai quando quase nenhum está, para não ficar piscando.
    func updateCompact() {
        var h = Hasher()
        h.combine(zoom)
        for n in nodes {
            h.combine(n.pos.x)
            h.combine(n.pos.y)
            h.combine(n.appear >= 1 && n.hide < 0.5)
        }
        let now = h.finalize()
        guard now != compactMeasured else { return }
        compactMeasured = now

        let seen = nodes.filter { !$0.isCore && $0.appear >= 1 && $0.hide < 0.5 }
        guard seen.count > 3, zoom > 0 else {
            compact = false
            return
        }
        let reach = 30 / zoom          // em unidades da rede
        var touching = 0
        for a in seen where seen.contains(where: { $0.id != a.id && simd_distance_squared($0.pos, a.pos) < reach * reach }) {
            touching += 1
        }
        let share = Float(touching) / Float(seen.count)
        compact = compact ? share > 0.08 : share > 0.25
    }

    // MARK: Conversões

    func screenPoint(_ world: SIMD2<Float>) -> CGPoint {
        let p = (world - cam) * zoom + viewSize * 0.5
        return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
    }
}
#endif
