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
                            }
                        }
                            .onTapGesture {
                                // foto fora do destaque conta como toque fora: só desfaz o destaque
                                guard !dim else { return focus.clearHighlight() }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                if zoomStart == nil {
                    zoomStart = scene.zoom
                    scene.autoFit = false
                }
                scene.zoom = min(max((zoomStart ?? 1) * Float(v.magnification), MemoryScene.minZoom), 3)
            }
            .onEnded { _ in zoomStart = nil }
    }
}

// MARK: - Pessoa

/// Pessoa: uma bola brilhante com as iniciais e o nome embaixo.
struct PersonBall: View {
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
private struct PhotoChip: View {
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

/// Painel de baixo enquanto escolhe: busca, pessoas e o botão para ver as fotos.
struct FocusChoosePanel: View {
    let focus: FocusController
    var rename: (String) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                TextField("Buscar pessoa", text: $query)
                    .focused($searching)
                    .submitLabel(.done)
                    .onSubmit { searching = false }
                    .foregroundStyle(Elo.cream)
                    .accessibilityIdentifier("albumSearchInput")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Elo.cream.opacity(0.65))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Limpar busca")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Capsule().fill(.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))

            let matches = focus.people(matching: query)
            let companions = focus.availableCompanions
            let names = query.isEmpty && companions != nil
                ? matches.filter { focus.selected.contains($0.id) || companions?.contains($0.id) == true }
                : matches
            if query.isEmpty, let companions, !companions.isEmpty || focus.selected.count == 1 {
                Text(companions.isEmpty ? "Ninguém com foto em comum nesta rede" : "Pessoas com fotos em comum")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Elo.cream.opacity(0.8))
            }
            if names.isEmpty {
                Text("Nenhuma pessoa encontrada").font(.footnote).foregroundStyle(Elo.cream.opacity(0.72))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(names) { person in chip(person) }
                    }
                    .padding(.bottom, 5)
                }
                .scrollIndicators(.hidden)
            }

            if focus.selected.isEmpty {
                Text("Escolha quem aparece nas fotos que você quer ver.")
                    .font(.footnote)
                    .foregroundStyle(Elo.cream.opacity(0.72))
            } else {
                HStack(spacing: 10) {
                    if focus.selected.count == 1, let id = focus.selected.first {
                        Button { rename(id) } label: { EloRoundIcon(symbol: "pencil") }
                            .buttonStyle(EloRaisedPressStyle())
                            .accessibilityLabel("Renomear pessoa")
                    }
                    Spacer(minLength: 0)
                    let count = focus.resultPhotos.count
                    Button {
                        searching = false
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        focus.confirm()
                    } label: {
                        Text(count == 1 ? "Ver 1 foto" : "Ver \(count) fotos")
                            .font(.system(.subheadline, design: .rounded, weight: .heavy))
                            .foregroundStyle(Elo.cream)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .eloRaisedControl(Capsule())
                    }
                    .buttonStyle(EloRaisedPressStyle())
                    .disabled(count == 0 || focus.switching)
                    .accessibilityIdentifier("albumConnections")
                }
            }
        }
    }

    private func chip(_ person: FocusPerson) -> some View {
        let selected = focus.selected.contains(person.id)
        let common = focus.sharedCount(for: person.id)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy) { focus.toggle(person.id) }
        } label: {
            HStack(spacing: 8) {
                PersonInitials(person: person, size: 28)
                    .frame(width: 28, height: 28)
                    .background(Color(hex: person.colorHex).opacity(0.85), in: Circle())
                    .overlay { FaceFill(face: focus.faces[person.id]) }
                    .overlay(Circle().strokeBorder(Color(hex: person.colorHex), lineWidth: 1.5))
                Text(person.name).font(.subheadline.weight(.semibold))
                Text(common ?? focus.count(for: person.id), format: .number).font(.caption)
                if selected { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
            }
            .foregroundStyle(Elo.cream)
            .padding(.leading, 8).padding(.trailing, 14)
            .frame(minHeight: 44)
            .eloRaisedControl(Capsule())
        }
        .buttonStyle(EloRaisedPressStyle())
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(common.map { String(localized: "\($0) em comum") } ??
                            String(localized: "\(focus.count(for: person.id)) fotos"))
    }
}

// MARK: - Vendo as fotos

/// Barra de baixo com as fotos à mostra: quem foi escolhido e o X que traz tudo de volta.
struct FocusResultsBar: View {
    let focus: FocusController

    var body: some View {
        let n = focus.resultPhotos.count
        let names = focus.selected.compactMap { focus.person($0)?.name }

        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(names.joined(separator: ", "))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(n == 1 ? "1 foto" : "\(n) fotos")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            Button {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                focus.backToChoosing()
            } label: {
                EloRoundIcon(symbol: "xmark")
            }
            .buttonStyle(EloRaisedPressStyle())
            .disabled(focus.switching)
            .accessibilityLabel("Trazer todos de volta")
            .accessibilityIdentifier("albumCloseConnections")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(.white.opacity(0.07), in: Capsule())
    }
}
