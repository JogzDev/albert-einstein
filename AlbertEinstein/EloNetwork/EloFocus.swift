#if DEBUG
import Foundation
import Observation
import simd

// Modo "Foco" da rede, como no Elo:
//  • as ramificações da árvore são as PESSOAS (uma bolinha na ponta de cada ramo);
//  • as fotos ficam ocultas até a escolha;
//  • escolhe pessoas e confirma: as outras somem no lugar, a árvore fica transparente e das
//    escolhidas brotam as fotos em que estão juntas e as fotos em que cada uma está sozinha;
//  • no X as fotos saem e tudo volta.
// Quem aparece em cada foto vem dos rostos reconhecidos e nomeados.

nonisolated struct FocusPerson: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let colorHex: UInt32
    /// Em quantas fotos da rede aparece.
    let weight: Int

    var initials: String {
        let parts = name.split(separator: " ")
        let letters = parts.count > 1 ? [parts[0].first, parts[1].first] : [parts.first?.first]
        return String(letters.compactMap { $0 })
    }
}

nonisolated enum FocusPeople {
    /// Os buffers do desenho reservam lugar para elas.
    static let maxPeople = 60
    static let palette: [UInt32] = [0xFF8FB1, 0x7FC8FF, 0xFFC46B, 0xB69CFF, 0xFF9F7A, 0x8FE0C8,
                                    0xE6A3D8, 0x9DD47A, 0xF2D16B, 0x86B5E8]
}

/// O rosto que preenche a bolinha de uma pessoa: de que foto vem e onde está nela.
nonisolated struct FocusFace: Hashable, Sendable {
    let photoID: String
    let box: CGRect
}

/// Uma foto da rede e quem aparece nela.
nonisolated struct FocusPhoto: Hashable, Sendable {
    let id: String
    let people: [String]
}

/// O que a rede desenha. Mudou: a rede se recolhe para a árvore e renasce.
nonisolated struct FocusData: Equatable, Sendable {
    var people: [FocusPerson] = []
    var photos: [FocusPhoto] = []
}

@Observable
final class FocusController {
    enum Phase { case choosing, results }

    private(set) var phase: Phase = .choosing
    private(set) var selected: [String] = []
    /// A rede desenhada no chão, com a árvore no centro.
    private(set) var scene: MemoryScene?
    var switching: Bool { scene?.isRetracting ?? false }

    private(set) var data = FocusData()
    var people: [FocusPerson] { data.people }
    /// Fora de `data`: um rosto melhor troca a imagem sem recolher e refazer a rede.
    var faces: [String: FocusFace] = [:]

    @ObservationIgnored private(set) var photoAt: [Int: FocusPhoto] = [:]
    @ObservationIgnored private(set) var personNodes: [String: Int] = [:]
    /// Tamanho da cena só com a árvore e as pessoas.
    @ObservationIgnored private var base: (nodes: Int, links: Int)?
    @ObservationIgnored private var fitTask: Task<Void, Never>?

    /// Espaço coberto no topo e no pé da tela, em pontos.
    private static let topSpace: Float = 150
    private var bottomSpace: Float { phase == .choosing ? 300 : 160 }

    // MARK: Ciclo

    /// Abre a rede, ou a refaz quando as pessoas ou as fotos mudam.
    func show(_ next: FocusData) {
        guard next != data || scene == nil else { return }
        data = next
        selected = selected.filter { id in next.people.contains { $0.id == id } }
        phase = .choosing
        guard let current = scene else {
            let s = build()
            scene = s
            grow(s)
            return
        }
        guard !current.isRetracting else { return }   // ao terminar de recolher, usa os dados mais novos
        current.retract { [weak self, weak current] in
            guard let self, self.scene === current else { return }
            let s = self.build()
            self.scene = s
            self.grow(s)
        }
    }

    func close() {
        fitTask?.cancel()
        scene = nil
        data = FocusData()
        faces = [:]
        selected = []
        photoAt = [:]
        personNodes = [:]
        base = nil
        phase = .choosing
    }

    private func grow(_ s: MemoryScene) {
        s.anchorCore = true
        s.autoFit = true
        s.snapFit = true
        s.coreLift = 0
        s.replayGrowth(after: 0.25)
        // nasce com a árvore no meio; com a câmera já presa a ela, a rede sobe para caber nos controles
        fitTask?.cancel()
        fitTask = Task { [weak self, weak s] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, let self, let s, s === self.scene else { return }
            self.fit(s)
        }
    }

    private func fit(_ s: MemoryScene) {
        s.insetTop = Self.topSpace
        s.insetBottom = bottomSpace
        s.coreLift = max(0, (s.insetBottom - s.insetTop) / 2)
        s.autoFit = true
    }

    // MARK: Ações

    /// Com muita gente, a visão geral precisa encolher as bolinhas e esconder os nomes.
    var crowded: Bool { data.people.count > 20 }

    /// Toque na árvore do centro: seleciona todas as pessoas ou, se já estão todas, nenhuma.
    func toggleAll() {
        guard phase == .choosing, !switching else { return }
        selected = selected.count == data.people.count ? [] : data.people.map(\.id)
        updateDimming()
    }

    func toggle(_ personID: String) {
        guard phase == .choosing else { return }
        if let i = selected.firstIndex(of: personID) { selected.remove(at: i) } else { selected.append(personID) }
        updateDimming()
    }

    /// As outras pessoas somem no lugar, a árvore fica transparente e as fotos brotam.
    func confirm() {
        guard !selected.isEmpty, !resultPhotos.isEmpty, !switching, let s = scene else { return }
        phase = .results
        clearHighlight(s)
        addPhotos(resultPhotos, for: Set(selected), to: s)
        setFocus(on: true, s)
        updateDimming()
        if s.coreLift > 0 { fit(s) }
    }

    /// Tira as fotos e traz tudo de volta.
    func backToChoosing() {
        guard phase == .results, !switching, let s = scene else { return }
        phase = .choosing
        clearHighlight(s)
        if let base {
            s.endDrag()
            s.trimGraph(nodes: base.nodes, links: base.links)
        }
        photoAt = [:]
        setFocus(on: false, s)
        updateDimming()
        if s.coreLift > 0 { fit(s) }
    }

    /// Pessoa tocada com as fotos à mostra: acendem as linhas das fotos em que ela aparece.
    /// Tocar de novo volta ao normal.
    func highlight(node: Int) {
        guard phase == .results, let s = scene, s.nodes.indices.contains(node),
              let personID = s.nodes[node].person?.id else { return }
        guard s.selectedID != node else { return clearHighlight(s) }
        s.selectedID = node
        s.litPhotoNodes = Set(photoAt.filter { $0.value.people.contains(personID) }.map(\.key))
    }

    private func clearHighlight(_ s: MemoryScene) {
        s.selectedID = nil
        s.litPhotoNodes = []
    }

    // MARK: Consultas

    /// Fotos em que as escolhidas estão juntas e fotos em que uma escolhida está sozinha.
    /// Foto de uma escolhida com alguém que não foi escolhido fica de fora.
    var resultPhotos: [FocusPhoto] {
        let want = Set(selected)
        guard !want.isEmpty else { return [] }
        return data.photos.filter { p in
            let chosen = p.people.filter(want.contains).count
            return chosen >= 2 || (chosen == 1 && p.people.count == 1)
        }
    }

    /// As fotos à mostra, na ordem em que brotaram.
    var shownPhotoIDs: [String] { photoAt.sorted { $0.key < $1.key }.map(\.value.id) }

    /// As fotos pelas quais dá para passar ao abrir `photoID` em tela cheia. Nil: o álbum inteiro.
    /// Com uma pessoa em destaque, só as dela (tocar numa foto apagada mostra as da seleção);
    /// sem destaque e com todas as pessoas selecionadas, o álbum; senão, as da seleção.
    func viewerPhotoIDs(opening photoID: String) -> [String]? {
        if let s = scene, let node = s.selectedID, s.nodes.indices.contains(node),
           let personID = s.nodes[node].person?.id {
            let theirs = photoAt.sorted { $0.key < $1.key }
                .filter { $0.value.people.contains(personID) }.map(\.value.id)
            if theirs.contains(photoID) { return theirs }
            return shownPhotoIDs
        }
        return selected.count == data.people.count ? nil : shownPhotoIDs
    }

    func person(_ id: String) -> FocusPerson? { data.people.first { $0.id == id } }

    func count(for personID: String) -> Int { data.photos.count { $0.people.contains(personID) } }

    func people(matching text: String) -> [FocusPerson] {
        let q = text.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? data.people : data.people.filter { $0.name.localizedStandardContains(q) }
    }

    // MARK: Montar a rede

    /// A árvore no centro e uma pessoa na ponta de cada ramo, fixas num anel em volta dela.
    private func build() -> MemoryScene {
        let s = MemoryScene()
        var nodes = [MemoryNode(id: 0, parent: nil, depth: 0, pos: .zero, isCore: true)]
        let people = data.people
        // dois anéis alternados; com muita gente eles se afastam do centro para manter, em cada um,
        // pelo menos `spacing` entre vizinhos
        let spacing: Float = 120
        let inner = max(250, spacing * Float(people.count) / (4 * .pi))
        let outer = inner + max(70, inner * 0.22)
        for (k, person) in people.enumerated() {
            let a = Float(k) / Float(max(people.count, 1)) * 2 * .pi - .pi / 2
            let rest = k % 2 == 0 ? inner : outer
            let n = MemoryNode(id: nodes.count, parent: 0, depth: 1, pos: SIMD2(cos(a), sin(a)) * rest,
                               restLength: rest, radius: 34)
            n.person = person
            n.pinned = true
            nodes.append(n)
        }
        s.loadGraph(nodes, extra: [])
        s.settle()
        base = (nodes: s.nodes.count, links: s.links.count)
        photoAt = [:]
        personNodes = Dictionary(nodes.compactMap { n in n.person.map { ($0.id, n.id) } }, uniquingKeysWith: { a, _ in a })
        updateDimming(s)
        return s
    }

    /// Foto com mais de uma escolhida brota de uma delas, nasce entre elas e se liga às outras;
    /// foto de uma escolhida sozinha fica em leque na ponta do ramo dela, para fora da árvore.
    private func addPhotos(_ photos: [FocusPhoto], for people: Set<String>, to s: MemoryScene) {
        guard let base else { return }
        s.endDrag()
        s.trimGraph(nodes: base.nodes, links: base.links)
        var newNodes: [MemoryNode] = []
        var newLinks: [MemoryLink] = []
        var map: [Int: FocusPhoto] = [:]
        var nextID = base.nodes

        var fan: [Int: [FocusPhoto]] = [:]
        for p in photos {
            let ids = p.people.filter(people.contains).compactMap { personNodes[$0] }
            guard let first = ids.first else { continue }
            fan[first, default: []].append(p)
        }
        for (owner, list) in fan.sorted(by: { $0.key < $1.key }) {
            let op = s.nodes[owner].pos
            let out = simd_length(op) > 1 ? simd_normalize(op) : SIMD2<Float>(0, -1)
            let baseAngle = atan2(out.y, out.x)
            for (i, p) in list.enumerated() where nextID < MemoryScene.maxNodes {
                let others = p.people.filter(people.contains).compactMap { personNodes[$0] }.filter { $0 != owner }
                let rest = Float.random(in: 105...150)
                let pos: SIMD2<Float>
                if let other = others.first {
                    pos = (op + s.nodes[other].pos) * 0.5 + SIMD2(Float.random(in: -20...20), Float.random(in: -20...20))
                } else {
                    let spread = Float(i) - Float(list.count - 1) / 2
                    let a = baseAngle + spread * 0.42
                    pos = op + SIMD2(cos(a), sin(a)) * rest
                }
                let n = MemoryNode(id: nextID, parent: owner, photoID: p.id, depth: 2, pos: pos,
                                   restLength: rest, radius: 16)
                n.revealDelay = Float(i) * 0.18
                newNodes.append(n)
                map[n.id] = p
                for o in others { newLinks.append(MemoryLink(a: n.id, b: o, kind: .person, strength: 0.7)) }
                nextID += 1
            }
        }
        s.appendGraph(newNodes, links: newLinks)
        photoAt = map
    }

    private func setFocus(on: Bool, _ s: MemoryScene) {
        let chosen = Set(selected)
        for (id, node) in personNodes where s.nodes.indices.contains(node) {
            s.nodes[node].hideTarget = on && !chosen.contains(id) ? 1 : 0
        }
        s.treeAlphaTarget = on ? 0.22 : 1
        s.wake()
    }

    private func updateDimming(_ s: MemoryScene? = nil) {
        guard let s = s ?? scene else { return }
        let chosen = Set(selected)
        s.dimmedNodes = chosen.isEmpty ? [] : Set(personNodes.filter { !chosen.contains($0.key) }.map(\.value))
    }
}
#endif
