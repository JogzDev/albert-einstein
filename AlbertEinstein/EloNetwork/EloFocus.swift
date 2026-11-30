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
    let date: Date?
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
    var photoFaces: [String: [CGRect]] = [:]

    @ObservationIgnored private var sharedPhotos: [String: [String: Int]] = [:]
    @ObservationIgnored private(set) var photoAt: [Int: FocusPhoto] = [:]
    @ObservationIgnored private(set) var personNodes: [String: Int] = [:]
    /// Tamanho da cena só com a árvore e as pessoas.
    @ObservationIgnored private var base: (nodes: Int, links: Int, positions: [SIMD2<Float>])?
    @ObservationIgnored private var fitTask: Task<Void, Never>?

    /// Espaço coberto no topo e no pé da tela, em pontos.
    private static let topSpace: Float = 150
    /// Embaixo: só a alça com o painel recolhido; o painel inteiro quando aberto.
    private var bottomSpace: Float { panelOpen ? (phase == .choosing ? 260 : 150) : 70 }
    /// O painel de pessoas (ou dos resultados) está aberto pela alça?
    var panelOpen = false {
        didSet {
            guard panelOpen != oldValue, let scene else { return }
            fit(scene)
        }
    }
    /// Largura da coluna de controles à direita (celular deitado); 0 em pé.
    var sidePanel: Float = 0 {
        didSet {
            guard sidePanel != oldValue, let scene else { return }
            fit(scene)
        }
    }

    // MARK: Ciclo

    /// Abre a rede, ou a refaz quando as pessoas ou as fotos mudam.
    func show(_ next: FocusData) {
        guard next != data || scene == nil else { return }
        data = next
        var counts: [String: [String: Int]] = [:]
        for photo in next.photos {
            for (index, person) in photo.people.enumerated() {
                for companion in photo.people.dropFirst(index + 1) {
                    counts[person, default: [:]][companion, default: 0] += 1
                    counts[companion, default: [:]][person, default: 0] += 1
                }
            }
        }
        sharedPhotos = counts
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
        panelOpen = false       // cada rede abre limpa, com o painel recolhido
        data = FocusData()
        sharedPhotos = [:]
        faces = [:]
        photoFaces = [:]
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
        s.insetRight = sidePanel
        s.replayGrowth(after: 0.25)
        // nasce com a árvore no meio; com a câmera já presa a ela, a rede sobe para caber nos controles
        fitTask?.cancel()
        fitTask = Task { [weak self, weak s] in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, let self, let s, s === self.scene else { return }
            self.fit(s)
        }
    }

    /// O celular girou: o espaço livre mudou, a rede se reenquadra.
    func refit() {
        guard let scene else { return }
        fit(scene)
    }

    private func fit(_ s: MemoryScene) {
        // deitado (tela baixa), os controles ficam na coluna ou recolhidos na alça da direita:
        // em cima só o título, embaixo quase nada
        let lying = sidePanel > 0 || s.viewSize.y < 520
        s.insetTop = lying ? 70 : Self.topSpace
        s.insetBottom = lying ? 20 : bottomSpace
        s.insetRight = sidePanel
        s.coreLift = max(0, (s.insetBottom - s.insetTop) / 2)
        s.anchorCore = phase == .choosing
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
        if let index = selected.firstIndex(of: personID) {
            selected.remove(at: index)
        } else {
            let companions = sharedPhotos[personID, default: [:]]
            selected = selected.filter { companions[$0] != nil } + [personID]
        }
        updateDimming()
    }

    /// As outras pessoas somem no lugar, a árvore fica transparente e as fotos brotam.
    func confirm() {
        let photos = resultPhotos
        guard !photos.isEmpty, !switching, let s = scene else { return }
        fitTask?.cancel()
        phase = .results
        clearHighlight(s)
        addPhotos(photos, for: Set(selected), to: s)
        setFocus(on: true, s)
        updateDimming()
        fit(s)
    }

    /// Tira as fotos e traz tudo de volta.
    func backToChoosing() {
        guard phase == .results, !switching, let s = scene else { return }
        phase = .choosing
        clearHighlight(s)
        if let base {
            s.endDrag()
            s.trimGraph(nodes: base.nodes, links: base.links)
            for node in s.nodes where node.person != nil {
                let position = base.positions[node.id]
                node.target = node.pos == position ? nil : position
            }
        }
        photoAt = [:]
        setFocus(on: false, s)
        updateDimming()
        fit(s)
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

    /// Toque fora: tira o destaque, se houver.
    func clearHighlight() {
        if let scene { clearHighlight(scene) }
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
            return chosen >= 2 || (chosen == 1 && (want.count == 1 || p.people.count == 1))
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

    var availableCompanions: Set<String>? {
        guard let first = selected.first else { return nil }
        return selected.dropFirst().reduce(into: Set(sharedPhotos[first, default: [:]].keys)) { result, person in
            result.formIntersection(sharedPhotos[person, default: [:]].keys)
        }
    }

    func sharedCount(for person: String) -> Int? {
        guard selected.count == 1, let first = selected.first else { return nil }
        return sharedPhotos[first]?[person]
    }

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
        base = (nodes: s.nodes.count, links: s.links.count, positions: nodes.map(\.pos))
        photoAt = [:]
        personNodes = Dictionary(nodes.compactMap { n in n.person.map { ($0.id, n.id) } }, uniquingKeysWith: { a, _ in a })
        updateDimming(s)
        return s
    }

    /// Cada foto brota de uma das escolhidas, se liga às outras e voa direto para a vaga dela.
    private func addPhotos(_ photos: [FocusPhoto], for people: Set<String>, to s: MemoryScene) {
        guard let base else { return }
        s.endDrag()
        s.trimGraph(nodes: base.nodes, links: base.links)

        // as pessoas à mostra, sempre na mesma ordem: a mesma seleção dá a mesma rede
        let shown = personNodes.filter { people.contains($0.key) }.map(\.value).sorted()
        let index = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($0.element, $0.offset) })
        let positions = EloPhotoSlots.peopleInFocus(shown.count)
        for (nodeID, position) in zip(shown, positions) {
            let node = s.nodes[nodeID]
            node.target = node.pos == position ? nil : position
        }
        let entries: [(photo: FocusPhoto, people: [Int])] = photos.prefix(MemoryScene.maxNodes - base.nodes)
            .compactMap { photo in
                let ids = photo.people.filter(people.contains).compactMap { personNodes[$0] }
                guard !ids.isEmpty else { return nil }
                return (photo, ids)
            }
        let places = EloPhotoSlots.layout(people: positions,
                                          photos: entries.map { $0.people.compactMap { index[$0] } })

        var newNodes: [MemoryNode] = []
        var newLinks: [MemoryLink] = []
        var map: [Int: FocusPhoto] = [:]
        for (i, (entry, place)) in zip(entries, places).enumerated() {
            let owner = entry.people[0]
            let from = s.nodes[owner].pos
            let n = MemoryNode(id: base.nodes + i, parent: owner, photoID: entry.photo.id, depth: 2,
                               pos: from + (place - from) * 0.35, restLength: simd_distance(from, place),
                               radius: 16, growthTime: 0.42 + Float(i % 3) * 0.06)
            n.target = place
            n.pinned = true                       // a simulação de forças não mexe nela
            n.revealDelay = min(Float(i) * 0.012, 0.35)
            newNodes.append(n)
            map[n.id] = entry.photo
            for other in entry.people.dropFirst() {
                newLinks.append(MemoryLink(a: n.id, b: other, kind: .person, strength: 0.7, growthTime: 0.6))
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
        // as pessoas escolhidas e, com as fotos abertas, as fotos delas (`photoAt` está vazio antes)
        s.auraNodes = Set(personNodes.filter { chosen.contains($0.key) }.map(\.value)).union(photoAt.keys)
    }
}
