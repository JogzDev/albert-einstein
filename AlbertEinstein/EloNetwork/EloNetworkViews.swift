import SwiftUI

/// Pessoas (bolinhas na ponta dos ramos) e fotos sobre a rede desenhada no chão.
struct EloNodesLayer: View {
    let focus: FocusController
    let onPhoto: (String) -> Void

    var body: some View {
        // sem relógio: a cena avisa (`redraw`) quando posições, zoom ou toques mudam
        if let scene = focus.scene {
            EloNodes(scene: scene, focus: focus, stamp: scene.redraw.stamp, onPhoto: onPhoto)
                .equatable()
        }
    }
}

private struct EloNodes: View, Equatable {
    // o que o `focus` muda chega pela observação; aqui só o que vem da cena
    static func == (a: EloNodes, b: EloNodes) -> Bool { a.scene === b.scene && a.stamp == b.stamp }

    let scene: MemoryScene
    let focus: FocusController
    let stamp: Int
    let onPhoto: (String) -> Void

    @State private var panStart: SIMD2<Float>?
    @State private var zoomStart: Float?

    var body: some View {
        let highlight = highlightSet()
        let chosen = Set(focus.selected)
        let choosing = focus.phase == .choosing
        let companions = choosing ? focus.availableCompanions : nil
        let crowded = choosing ? focus.crowded : chosen.count > 20
        // Keep items just outside the frame ready while dragging and zooming.
        let margin: CGFloat = 140
        let nearby = CGRect(x: -margin, y: -margin, width: CGFloat(scene.viewSize.x) + 2 * margin,
                           height: CGFloat(scene.viewSize.y) + 2 * margin)

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { scene.autoFit = true }
                .onTapGesture { focus.clearHighlight() }
                .accessibilityHidden(true)

            // a raiz é a árvore: tocar nela seleciona todas as pessoas, ou tira a seleção
            if focus.phase == .choosing, scene.hasCore, let core = scene.nodes.first {
                let side = min(max(140 * CGFloat(scene.zoom), 64), 130)
                let all = chosen.count == focus.people.count
                Color.clear
                    .frame(width: side, height: side)
                    .contentShape(Circle())
                    .onTapGesture {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        CoachTips.shared.complete(.chooseAll)
                        withAnimation(.snappy) { focus.toggleAll() }
                    }
                    .accessibilityElement()
                    .accessibilityLabel(all ? "Tirar a seleção de todas as pessoas" : "Selecionar todas as pessoas")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { focus.toggleAll() }
                    .accessibilityIdentifier("networkTreeSelectAll")
                    .position(scene.screenPoint(core.pos))
            }

            ForEach(scene.nodes.filter { !$0.isCore && $0.hide < 1 && nearby.contains(scene.screenPoint($0.pos)) }) { n in
                let dim = highlight.map { !$0.contains(n.id) } ?? false
                let linked = n.person.map { companions?.contains($0.id) == true } == true
                let shaded = !chosen.isEmpty && !linked && n.person.map { !chosen.contains($0.id) } == true
                Group {
                    if let p = n.person, scene.compact {
                        // contorno claro em quem está na seleção ou no destaque, como na bolinha de perto
                        PersonDot(person: p, selected: chosen.contains(p.id) || linked || highlight?.contains(n.id) == true,
                                  focused: scene.selectedID == n.id)
                            .onTapGesture { tap(n, p) }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(p.name)
                            .accessibilityAddTraits(chosen.contains(p.id) ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { tap(n, p) }
                    } else if let p = n.person {
                        PersonBall(person: p, face: focus.faces[p.id], zoom: scene.zoom, crowded: crowded,
                                   selected: chosen.contains(p.id) || linked || scene.selectedID == n.id,
                                   // de longe os nomes se atropelam: fica o de quem foi tocado
                                   named: !crowded || scene.zoom >= 0.45 || scene.selectedID == n.id,
                                   checkmark: choosing && chosen.contains(p.id))
                            .equatable()
                            .onTapGesture { tap(n, p) }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(p.name)
                            .accessibilityAddTraits(chosen.contains(p.id) ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { tap(n, p) }
                    } else if let id = n.photoID {
                        Group {
                            if scene.compact {
                                PhotoDot(highlighted: highlight != nil && !dim)
                            } else {
                                PhotoChip(id: id, date: focus.photoAt[n.id]?.date, faces: focus.photoFaces[id] ?? [],
                                          node: n.id, zoom: scene.zoom,
                                          highlighted: highlight != nil && !dim)
                                    .equatable()
                            }
                        }
                            .onTapGesture {
                                // foto fora do destaque conta como toque fora: só desfaz o destaque
                                guard !dim else { return focus.clearHighlight() }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                CoachTips.shared.complete(.openPhoto)
                                onPhoto(id)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Foto")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onPhoto(id) }
                    }
                }
                .scaleEffect(CGFloat(0.3 + 0.7 * n.appear))
                .opacity(Double((1 - n.hide) * min(n.appear * 1.6, 1)) * (dim ? 0.22 : (shaded ? 0.34 : 1)))
                .animation(.easeOut(duration: 0.3), value: shaded)
                .allowsHitTesting(n.appear > 0.5 && n.hide < 0.5)
                .position(scene.screenPoint(n.pos))
                .zIndex(n.person != nil ? 1 : 0)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(panGesture)
        .simultaneousGesture(zoomGesture)
    }

    private func tap(_ n: MemoryNode, _ p: FocusPerson) {
        UISelectionFeedbackGenerator().selectionChanged()
        if focus.phase == .choosing {
            withAnimation(.snappy) { focus.toggle(p.id) }
        } else {
            CoachTips.shared.complete(.highlightPerson)
            focus.highlight(node: n.id)
        }
    }

    /// Pessoa tocada (com as fotos à mostra): ela, as fotos dela e quem aparece junto.
    private func highlightSet() -> Set<Int>? {
        guard focus.phase == .results, let id = scene.selectedID, scene.nodes.indices.contains(id),
              let pid = scene.nodes[id].person?.id else { return nil }
        var out: Set<Int> = [id]
        var together: Set<String> = []
        for (node, photo) in focus.photoAt where photo.people.contains(pid) {
            out.insert(node)
            together.formUnion(photo.people)
        }
        for (p, node) in focus.personNodes where together.contains(p) { out.insert(node) }
        return out
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { v in
                focus.networkMoved()
                if panStart == nil {
                    panStart = scene.cam
                    scene.autoFit = false
                }
                let delta = SIMD2<Float>(Float(v.translation.width), Float(v.translation.height))
                scene.cam = (panStart ?? scene.cam) - delta / scene.zoom
            }
            .onEnded { _ in panStart = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                focus.networkMoved()
                if zoomStart == nil {
                    zoomStart = scene.zoom
                    scene.autoFit = false
                }
                scene.zoom = min(max((zoomStart ?? 1) * Float(v.magnification), MemoryScene.minZoom), 3)
            }
            .onEnded { _ in
                zoomStart = nil
                CoachTips.shared.complete(.zoomNetwork)
            }
    }
}

// MARK: - Pessoa

/// Pessoa: uma bola brilhante com as iniciais e o nome embaixo.
struct PersonBall: View, Equatable {
    let person: FocusPerson
    var face: FocusFace? = nil
    let zoom: Float
    var crowded = false
    var selected = false
    var named = true
    var checkmark = false

    var body: some View {
        let d = PersonBall.diameter(zoom, crowded: crowded)
        let color = Color(hex: person.colorHex)

        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [color.opacity(0.95), color.opacity(0.55), Color.black.opacity(0.6)],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: d * 0.75))
                PersonInitials(person: person, size: d)
                FaceFill(face: face)
                // aro na cor da pessoa, para reconhecê-la mesmo com o rosto; branco quando escolhida
                Circle().strokeBorder(selected ? .white.opacity(0.95) : color,
                                      lineWidth: selected ? 2.5 : max(1, d * 0.05))
            }
            .frame(width: d, height: d)
            .shadow(color: color.opacity(selected ? 0.95 : 0.6), radius: selected ? 14 : 8)
            .overlay(alignment: .topTrailing) {
                if checkmark {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: max(d * 0.34, min(13, d * 0.55)), weight: .bold))
                        .foregroundStyle(.black, Elo.leaf)
                        .offset(x: 4, y: -4)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .scaleEffect(selected ? 1.12 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: selected)

            Text(person.name)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .fixedSize()
                .shadow(color: .black, radius: 3)
                .opacity(named ? 1 : 0)
        }
        // o centro da bola (não do conjunto) fica no ponto da rede
        .offset(y: 9)
        // a área de toque segue a bola e nunca fica menor que 44 pt, mesmo de longe
        .contentShape(BallHitArea(diameter: d))
    }

    /// Numa rede cheia a bolinha pode encolher de longe; a área de toque continua com 44 pt.
    static func diameter(_ zoom: Float, crowded: Bool = false) -> CGFloat {
        guard zoom.isFinite else { return 30 }
        return min(max(48 * CGFloat(zoom), crowded ? 16 : 30), 62)
    }
}

/// Círculo de toque centrado na bola (que fica no alto do conjunto bola + nome).
private struct BallHitArea: Shape {
    let diameter: CGFloat

    func path(in rect: CGRect) -> Path {
        let side = max(diameter + 12, 44)
        return Path(ellipseIn: CGRect(x: rect.midX - side / 2, y: rect.minY + (diameter - side) / 2,
                                      width: side, height: side))
    }
}

struct PersonInitials: View {
    let person: FocusPerson
    let size: CGFloat

    var body: some View {
        Text(person.initials)
            .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 2)
    }
}

/// O recorte do rosto, redondo. Sem rosto (ou sem poder ler a foto) não desenha nada: ficam as iniciais.
struct FaceFill: View {
    let face: FocusFace?
    @State private var image: UIImage?

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    var body: some View {
        // a cor vazia segura o tamanho; a imagem preenche por cima e o círculo corta
        Color.clear
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(Circle())
            .task(id: face) {
                image = nil
                guard let face, !face.photoID.hasPrefix("synthetic-") else { return }
                let key = "\(face.photoID)|\(face.box.debugDescription)" as NSString
                if let cached = Self.cache.object(forKey: key) {
                    image = cached
                } else if PhotoLibrary.canRead,
                          let crop = await PhotoLibrary.faceCrop(for: face.photoID, box: face.box), !Task.isCancelled {
                    let cost = crop.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                    Self.cache.setObject(crop, forKey: key, cost: cost)
                    image = crop
                }
            }
    }
}

// MARK: - De longe

/// Pessoa vista de longe: um ponto na cor dela. A área de toque continua com 44 pt.
private struct PersonDot: View {
    let person: FocusPerson
    let selected: Bool
    var focused = false

    var body: some View {
        let side: CGFloat = focused ? 15 : (selected ? 12 : 9)
        Circle()
            .fill(Color(hex: person.colorHex))
            .frame(width: side, height: side)
            .overlay { if selected || focused { Circle().strokeBorder(.white.opacity(0.95), lineWidth: 2) } }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

/// Foto vista de longe: um retângulo pequeno, cor de papel.
private struct PhotoDot: View {
    let highlighted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Color(hex: 0xF5F2EA))
            .frame(width: highlighted ? 8 : 6, height: highlighted ? 10 : 7.5)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

// MARK: - Foto

/// Foto na rede: uma polaroid pequena, com o recorte em torno dos rostos.
private struct PhotoChip: View, Equatable {
    let id: String
    let date: Date?
    let faces: [CGRect]
    let node: Int
    let zoom: Float
    var highlighted = false

    var body: some View {
        let w = zoom.isFinite ? min(max(50 * CGFloat(zoom), 34), 124) : 34
        let glow = Color(hex: 0xBFFFC4)
        // A polaroid é montada sempre no tamanho máximo e só encolhida pela escala: no zoom a
        // camada já pintada é reaproveitada, em vez de a CPU redesenhar degradês e foto a cada quadro.
        let scale = w / Self.drawnWidth
        let drawn = Polaroid(width: Self.drawnWidth, glossy: true, date: date) {
            FramedPhoto(id: id, faces: faces, side: 360)
        }

        drawn
            .scaleEffect(scale)
            .frame(width: w, height: drawn.height * scale)
            .shadow(color: glow.opacity(highlighted ? 0.95 : 0.5), radius: highlighted ? 14 : 6)
        .rotationEffect(.degrees(Double((node * 37) % 13) - 6))
        .contentShape(Rectangle().inset(by: min(0, (w - 44) / 2)))
    }

    private static let drawnWidth: CGFloat = 124
}

// MARK: - Escolher pessoas

/// O pé da rede: a lupa à esquerda, a seleção atual no meio e, à direita, o botão que abre ou fecha
/// as fotos. A lupa sobe a barra de busca com o teclado; ao digitar, as sugestões aparecem acima dela.
/// Tocar numa sugestão leva a bolinha da pessoa para a seleção; tocar na bolinha a tira de lá.
struct FocusSearchBar: View {
    let focus: FocusController
    @State private var query = ""
    @State private var typing = false
    @FocusState private var fieldFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if typing {
                let lying = verticalSize == .compact
                let searched = !query.trimmingCharacters(in: .whitespaces).isEmpty
                let people = focus.people(matching: query)
                let companions = focus.availableCompanions
                let connected = people.filter { companions?.contains($0.id) == true && !focus.selected.contains($0.id) }
                let suggestingConnections = companions != nil && (!searched || !connected.isEmpty)
                let matches = Array((suggestingConnections ? connected : people).prefix(lying ? 8 : 5))
                VStack(spacing: 10) {
                    // deitado, o teclado deixa pouca altura: as sugestões viram uma fileira só
                    // e as bolinhas ficam de fora (quem já está escolhido aparece com o ✓)
                    if searched || suggestingConnections {
                        Group {
                            if suggestingConnections && matches.isEmpty {
                                Text("Nenhuma outra pessoa com fotos em comum")
                                    .font(.footnote)
                                    .foregroundStyle(Elo.cream.opacity(0.85))
                            } else {
                                if suggestingConnections && !lying {
                                    Text("Pessoas com fotos em comum")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Elo.cream.opacity(0.85))
                                }
                                if lying { suggestionRow(matches) } else { suggestions(matches) }
                            }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if !lying, !focus.selected.isEmpty { balls(compact: false) }
                    field
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                // deitado, a busca não se estica pela tela toda
                .frame(maxWidth: lying ? 520 : .infinity)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    if focus.phase == .choosing, !focus.people.isEmpty { searchButton }
                    // a fileira para antes do botão da direita, esfumaçando; some enquanto a rede é mexida
                    balls(compact: true)
                        // deitado, a fileira vai só até pouco antes do meio da tela
                        .frame(maxWidth: verticalSize == .compact ? max(width / 2 - 56 - 10 - 24, 80) : .infinity,
                               alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(focus.moving ? 0 : 1)
                        .allowsHitTesting(!focus.moving)
                        .animation(.easeInOut(duration: 0.35), value: focus.moving)
                    photosButton
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.snappy, value: typing)
        .animation(.snappy, value: query.isEmpty)
        .animation(.snappy, value: focus.selected)
        .animation(.snappy, value: focus.phase)
        .onChange(of: fieldFocused) { _, focused in
            if !focused { closeSearch() }
        }
        .onChange(of: focus.phase) { _, phase in
            if phase != .choosing { closeSearch() }
        }
    }

    // MARK: Botões

    private var searchButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            typing = true
        } label: {
            EloRoundIcon(symbol: "magnifyingglass", size: 56)
        }
        .buttonStyle(EloRaisedPressStyle())
        .accessibilityLabel("Buscar pessoa")
        .accessibilityIdentifier("albumSearch")
        .transition(.scale.combined(with: .opacity))
    }

    /// Escolhendo: abre a rede de fotos de quem está na seleção. Com as fotos à mostra: o X que
    /// volta a escolher, sem perder a seleção.
    @ViewBuilder private var photosButton: some View {
        if focus.phase == .results {
            Button {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                focus.backToChoosing()
            } label: {
                EloRoundIcon(symbol: "xmark", size: 56)
            }
            .buttonStyle(EloRaisedPressStyle())
            .disabled(focus.switching)
            .accessibilityLabel("Fechar a rede de fotos")
            .accessibilityIdentifier("albumCloseConnections")
            .transition(.scale.combined(with: .opacity))
        } else if !focus.selected.isEmpty {
            let count = focus.resultPhotos.count
            Button {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                focus.confirm()
            } label: {
                EloRoundIcon(symbol: "point.3.filled.connected.trianglepath.dotted", size: 56)
            }
            .buttonStyle(EloRaisedPressStyle())
            .disabled(count == 0 || focus.switching)
            .accessibilityLabel(count == 1 ? "Ver 1 foto" : "Ver \(count) fotos")
            .accessibilityIdentifier("albumConnections")
            .transition(.scale.combined(with: .opacity))
        }
    }

    // MARK: Seleção

    /// Só quem está escolhido, na ordem em que entrou. Fora da busca, menores e um pouco
    /// sobrepostas, com a ponta da direita sumindo num degradê.
    private func balls(compact: Bool) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: compact ? -9 : 8) {
                ForEach(focus.selected.compactMap(focus.person), id: \.id) { person in
                    ball(person, size: compact ? 34 : 44)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.vertical, 6)
            .padding(.leading, 2)
            .padding(.trailing, compact ? 28 : 2)       // a última não para debaixo do degradê
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.leading)      // começa pela primeira; o resto esfumaça junto ao botão
        .mask {
            HStack(spacing: 0) {
                Rectangle()
                if compact {
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 32)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ball(_ person: FocusPerson, size: CGFloat) -> some View {
        let canRemove = focus.phase == .choosing
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            focus.toggle(person.id)
        } label: {
            face(person, size: size)
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: size < 40 ? 1.5 : 2))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        }
        .buttonStyle(EloRaisedPressStyle())
        .allowsHitTesting(canRemove)
        .accessibilityLabel(person.name)
        .accessibilityIdentifier("albumSelectedPerson")
        .accessibilityHint(canRemove ? "Tira da seleção" : "")
    }

    private func face(_ person: FocusPerson, size: CGFloat) -> some View {
        PersonInitials(person: person, size: size)
            .frame(width: size, height: size)
            .background(Color(hex: person.colorHex).opacity(0.85), in: Circle())
            .overlay { FaceFill(face: focus.faces[person.id]) }
            .clipShape(Circle())
    }

    // MARK: Busca

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
            TextField("Buscar pessoa", text: $query)
                .focused($fieldFocused)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .onSubmit { fieldFocused = false }
                .foregroundStyle(Elo.cream)
                .accessibilityIdentifier("albumSearchInput")
                .onAppear { fieldFocused = true }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Elo.cream.opacity(0.65))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Limpar busca")
            }
        }
        .font(.body)
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .background {
            Capsule().fill(.thinMaterial)
            Capsule().fill(Elo.panel.opacity(0.62))
        }
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 1))
    }

    private func suggestions(_ matches: [FocusPerson]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 0) {
            if matches.isEmpty {
                Text("Nenhuma pessoa encontrada")
                    .font(.subheadline)
                    .foregroundStyle(Elo.cream.opacity(0.72))
                    .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, person in
                    if index > 0 { Divider().overlay(.white.opacity(0.08)).padding(.leading, 60) }
                    suggestion(person)
                }
            }
        }
        .padding(.vertical, 4)
        .background {
            shape.fill(.thinMaterial)
            shape.fill(Elo.panel.opacity(0.62))
        }
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }

    /// Deitado: as sugestões numa fileira de cápsulas, logo acima da barra.
    private func suggestionRow(_ matches: [FocusPerson]) -> some View {
        Group {
            if matches.isEmpty {
                Text("Nenhuma pessoa encontrada")
                    .font(.subheadline)
                    .foregroundStyle(Elo.cream.opacity(0.8))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background { Capsule().fill(.thinMaterial); Capsule().fill(Elo.panel.opacity(0.62)) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(matches) { person in
                            let chosen = focus.selected.contains(person.id)
                            Button { pick(person) } label: {
                                HStack(spacing: 8) {
                                    face(person, size: 30)
                                    Text(person.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if let count = focus.sharedCount(for: person.id) {
                                        Text(count, format: .number).font(.caption)
                                    }
                                    if chosen { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                                }
                                .foregroundStyle(Elo.cream)
                                .padding(.leading, 7).padding(.trailing, 14)
                                .frame(minHeight: 44)
                                .background { Capsule().fill(.thinMaterial); Capsule().fill(Elo.panel.opacity(0.62)) }
                                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(person.name)
                            .accessibilityValue(photoCount(for: person))
                            .accessibilityIdentifier("albumPersonSuggestion")
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func pick(_ person: FocusPerson) {
        UISelectionFeedbackGenerator().selectionChanged()
        if !focus.selected.contains(person.id) { focus.toggle(person.id) }
        query = ""
    }

    private func suggestion(_ person: FocusPerson) -> some View {
        let chosen = focus.selected.contains(person.id)
        let count = photoCount(for: person)
        return Button {
            pick(person)
        } label: {
            HStack(spacing: 12) {
                face(person, size: 34)
                    .overlay(Circle().strokeBorder(Color(hex: person.colorHex), lineWidth: 1.5))
                Text(person.name).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text(count)
                    .font(.footnote).foregroundStyle(Elo.cream.opacity(0.65))
                if chosen { Image(systemName: "checkmark").font(.footnote.weight(.bold)) }
            }
            .foregroundStyle(Elo.cream)
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(person.name)
        .accessibilityValue(count)
        .accessibilityIdentifier("albumPersonSuggestion")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func photoCount(for person: FocusPerson) -> String {
        if let count = focus.sharedCount(for: person.id) { return String(localized: "\(count) em comum") }
        let count = focus.count(for: person.id)
        return count == 1 ? String(localized: "1 foto") : String(localized: "\(count) fotos")
    }

    private func closeSearch() {
        fieldFocused = false
        query = ""
        typing = false
    }
}
