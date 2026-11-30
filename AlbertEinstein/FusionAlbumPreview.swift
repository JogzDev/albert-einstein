import RedeKit
import SwiftData
import SwiftUI

struct FusionAlbumPreview: View {
    static let headerHeight: CGFloat = 54

    let album: Album
    var showsForest = false
    var closeAlbum: (() -> Void)? = nil
    var focusChanged: (Bool) -> Void = { _ in }
    var presentationChanged: (Bool) -> Void = { _ in }
    var hubChanged: ((AlbumNetworkHub) -> Void)?
    /// Na floresta a rede é a do Elo: desenhada no chão, em volta da árvore.
    var elo: FocusController? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var people: [Person]
    @State private var undoNotice: UUID?
    @State private var growing: String?
    @State private var pendingGrowth: String?
    @State private var selected: [String] = []
    @State private var showingConnections = false
    @State private var showingLibrary = false
    /// Em "Todas as fotos": escolhendo várias para tirar da rede.
    @State private var choosingPhotos = false
    @State private var chosenPhotos: Set<String> = []
    @State private var confirmingRemoval = false
    @State private var locatedPerson: String?
    @State private var incompatibleTap: UUID?
    @State private var openedPhoto: PhotoFocus?
    @State private var panel: Panel?
    @State private var renameTarget: Person?
    @State private var analysisRun: UUID?
    @State private var analysisRetry = 0
    @State private var analysisReport = FusionAlbumActions.AnalysisReport()
    @State private var rejectedPhotos = 0
    @Namespace private var photoTransition

    #if DEBUG && targetEnvironment(simulator)
    @State private var ranPresentationDemo = false
    @State private var replayedDemo = false
    #endif

    private struct PhotoFocus: Identifiable {
        let id: String
        let ids: [String]
        let dates: [String: Date]
    }

    private struct AnalysisRequest: Hashable {
        let ids: [String]
        let retry: Int
    }

    private struct FocusSnapshot {
        var data = FocusData()
        var faces: [String: FocusFace] = [:]
        var photoFaces: [String: [CGRect]] = [:]
    }

    private enum Panel: String, Identifiable {
        case photos, faces, search
        var id: Self { self }
    }

    private var actions: FusionAlbumActions { .init(context: context, people: people) }
    private var obscured: Bool { openedPhoto != nil || panel != nil || renameTarget != nil }
    private var unnamedCount: Int { album.photos.flatMap(\.faces).count { !$0.isDeleted && $0.person == nil } }

    @Environment(\.verticalSizeClass) private var verticalSize
    private var landscape: Bool { verticalSize == .compact }

    var body: some View {
        let photos = album.orderedPhotos
        let graph = elo == nil ? FusionAlbumActions.graph(for: album) : nil
        let focusedPhotos = graph?.focusedPhotos(for: selected) ?? []
        let inFocus = showingConnections && !focusedPhotos.isEmpty
        let request = AnalysisRequest(ids: photos.map(\.localIdentifier), retry: analysisRetry)

        let snapshot = elo.map { _ in focusSnapshot(photos) }

        ZStack {
        if let elo, !showingLibrary {
            EloNodesLayer(focus: elo) { id in
                let result = elo.viewerPhotoIDs(opening: id)?.compactMap { shownID in
                    photos.first { $0.localIdentifier == shownID }
                } ?? photos
                if let photo = result.first(where: { $0.localIdentifier == id }) { open(photo, in: result) }
            }
            .ignoresSafeArea()
        }
        VStack(spacing: 0) {
            header(canSearch: !inFocus && graph?.photoIDsByPerson.isEmpty == false)
                .zIndex(1)
            if let elo, !showingLibrary {
                eloArea(elo)
            } else if showingLibrary {
                library(photos)
            } else if let graph {
                FusionNetworkPreview(
                    photos: photos, personOrder: album.personOrder, graph: graph, growing: inFocus ? nil : growing,
                    selected: selected, isVisible: !obscured, showsForest: showsForest,
                    focusedPhotos: inFocus ? focusedPhotos : [], locatedPerson: locatedPerson,
                    photoTransition: photoTransition, hubChanged: hubChanged,
                    selectPerson: toggle, renamePerson: { renameTarget = $0 }
                ) { id in
                    let visible = Set(focusedPhotos.map(\.id))
                    let result = photos.filter { visible.contains($0.localIdentifier) }
                    if let photo = result.first(where: { $0.localIdentifier == id }) { open(photo, in: result) }
                }
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 16)

                VStack(spacing: 6) {
                    if inFocus {
                        focusedControls(photoCount: focusedPhotos.count)
                    } else {
                        controls(photoCount: focusedPhotos.count)
                        analysisStatus
                    }
                }
                .padding(.horizontal, 18)
                .frame(minHeight: 70)
                .padding(.bottom, 10)
            }
        }
        }
        .background {
            if showingLibrary || !showsForest || (inFocus && elo == nil) { BotanicalPaper().ignoresSafeArea() }
        }
        .onChange(of: snapshot?.data, initial: true) { _, data in
            if let data { elo?.show(data) }
        }
        .onChange(of: snapshot?.faces, initial: true) { _, faces in elo?.faces = faces ?? [:] }
        .onChange(of: snapshot?.photoFaces, initial: true) { _, faces in elo?.photoFaces = faces ?? [:] }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $panel, onDismiss: playPendingGrowth) { route in
            if route == .search, let graph {
                AlbumPersonSearch(people: people.filter { graph.photoIDsByPerson[$0.id.uuidString] != nil }) { person in
                    locatedPerson = person.id.uuidString
                    panel = nil
                }
            } else {
                let before = graph ?? FusionAlbumActions.graph(for: album)
                AlbumAddition(album: album, searchName: selected.count == 1 ? nameOfSelection : nil,
                              startsWithPeople: route == .faces) { person in
                    if let person { didName(person, before: before) }
                    else { undoNotice = UUID() }
                }
            }
        }
        .sheet(item: $renameTarget) { person in
            PersonRenameSheet(person: person) { undoNotice = UUID() }
        }
        .fullScreenCover(item: $openedPhoto) { photo in
            PhotoPresentation(sourceID: photo.id, namespace: photoTransition) { close in
                PhotoViewer(ids: photo.ids, dates: photo.dates, initialID: photo.id, thumbnails: [:],
                            polaroid: true, editing: photoEditing, select: { _ in }, close: close)
            }
        }
        .onChange(of: graph?.photoIDsByPerson) {
            guard let graph else { return }
            selected = selected.reduce(into: []) { current, id in
                current = graph.selection(current, toggling: id)
            }
        }
        .onChange(of: focusedPhotos.isEmpty) {
            if focusedPhotos.isEmpty { showingConnections = false }
        }
        .onChange(of: selected, initial: true) { focusChanged(!selected.isEmpty) }
        .onChange(of: obscured || (inFocus && elo == nil) || showingLibrary, initial: true) { _, inactive in
            presentationChanged(inactive)
        }
        .task(id: incompatibleTap) {
            guard incompatibleTap != nil else { return }
            try? await Task.sleep(for: .seconds(2.7))
            if !Task.isCancelled { incompatibleTap = nil }
        }
        .task(id: request, priority: .utility) { await analyze() }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: unnamedCount) {
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: "demoAlbumNaming"), defaults.bool(forKey: "demoAlbumAnimation"),
                  !replayedDemo, let ask = await FusionAlbumActions.asks(for: album, people: people).first,
                  !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            replayedDemo = true
            let before = graph ?? FusionAlbumActions.graph(for: album)
            if let person = actions.name(ask.faces, as: "Ana", in: album) { didName(person, before: before) }
        }
        .task {
            guard !ranPresentationDemo else { return }
            ranPresentationDemo = true
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: "demoAlbumNaming") else { return }
            if defaults.bool(forKey: "demoAlbumPicker") { panel = .photos }
            let selectsPerson = defaults.bool(forKey: "demoForestFocus")
            let opensPhoto = defaults.bool(forKey: "demoAlbumFocus")
            guard selectsPerson || opensPhoto else { return }
            let demoGraph = graph ?? FusionAlbumActions.graph(for: album)
            if selectsPerson, let id = album.personOrder.first(where: demoGraph.nodeIDs.contains) {
                try? await Task.sleep(for: .milliseconds(1_250))
                if !Task.isCancelled { selected = [id] }
            }
            if opensPhoto {
                try? await Task.sleep(for: .milliseconds(550))
                let selection = demoGraph.photoIDs(containingAll: selected)
                let visible = album.orderedPhotos.filter { selection?.contains($0.localIdentifier) ?? true }
                if !Task.isCancelled, let photo = visible.first { open(photo, in: visible) }
            }
        }
        #endif
        .task(id: growing) {
            guard growing != nil else { return }
            try? await Task.sleep(for: .seconds(0.9))
            if !Task.isCancelled { growing = nil }
        }
        .task(id: undoNotice) {
            guard undoNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { undoNotice = nil }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if panel == nil, undoNotice != nil, Undo.manager.canUndo {
                Button("Desfazer", systemImage: "arrow.uturn.backward") {
                    growing = nil
                    Undo.manager.undo()
                    context.processPendingChanges()
                    undoNotice = nil
                    rejectedPhotos = 0
                }
                .buttonStyle(GlassButtonStyle())
                .padding(.bottom, 5)
            }
        }
    }

    /// Lê os rostos uma vez para montar os vínculos, os recortes e a imagem de cada pessoa.
    private func focusSnapshot(_ photos: [Photo]) -> FocusSnapshot {
        var snapshot = FocusSnapshot()
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        var largest: [String: Double] = [:]
        var members: [FocusPhoto] = []
        for photo in photos {
            let photoID = photo.localIdentifier
            var ids = Set<String>()
            var boxes: [CGRect] = []
            for face in photo.faces where !face.isDeleted {
                let box = face.box
                boxes.append(box)
                guard let person = face.person else { continue }
                let id = person.id.uuidString
                if ids.insert(id).inserted {
                    names[id] = person.isOwner ? String(localized: "Eu") : person.name
                    counts[id, default: 0] += 1
                }
                let area = face.width * face.height
                if area > largest[id, default: -.infinity], let reference = face.photo {
                    largest[id] = area
                    snapshot.faces[id] = FocusFace(photoID: reference.localIdentifier, box: box)
                }
            }
            if snapshot.photoFaces[photoID] == nil { snapshot.photoFaces[photoID] = boxes }
            if !ids.isEmpty {
                members.append(FocusPhoto(id: photoID, people: ids.sorted(), date: photo.date))
            }
        }
        let saved = album.personOrder.filter { names[$0] != nil }
        let savedIDs = Set(saved)
        let order = (saved + names.keys.filter { !savedIDs.contains($0) }.sorted()).prefix(FocusPeople.maxPeople)
        let kept = Set(order)
        snapshot.data = FocusData(
            people: order.enumerated().map { index, id in
                FocusPerson(id: id, name: names[id] ?? "", colorHex: FocusPeople.palette[index % FocusPeople.palette.count],
                            weight: counts[id] ?? 0)
            },
            photos: members.compactMap { member in
                let ids = member.people.filter(kept.contains)
                return ids.isEmpty ? nil : FocusPhoto(id: member.id, people: ids, date: member.date)
            })
        return snapshot
    }

    /// A lupa, as pessoas escolhidas e o botão das fotos ficam no pé da rede.
    private func eloArea(_ focus: FocusController) -> some View {
        let tips = focus.people.isEmpty ? []
            : focus.phase == .results ? [CoachTip.highlightPerson, .openPhoto, .zoomNetwork] : [.chooseAll]
        return VStack(spacing: 10) {
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            CoachTipView(tips: tips)
                .allowsHitTesting(false)
            eloStatus(focus)
            FocusSearchBar(focus: focus)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, landscape ? 12 : 6)
        .onChange(of: landscape, initial: true) { _, lying in focus.isLandscape = lying }
    }

    private var reviewFacesTitle: String {
        unnamedCount > 0 ? String(localized: "Revisar rostos (\(unnamedCount))") : String(localized: "Revisar rostos")
    }

    /// Aviso discreto, só enquanto há algo a dizer: a análise em andamento (ou parada por um problema),
    /// fotos que ficaram de fora, ou ninguém nomeado ainda.
    @ViewBuilder private func eloStatus(_ focus: FocusController) -> some View {
        let remaining = album.photos.count { $0.analysisVersion < FaceAnalyzer.analysisVersion }
        let message: String? = analysisRun != nil && remaining > 0 ? String(localized: "Analisando as fotos")
            : remaining > 0 ? analysisProblem
            : rejectedPhotos > 0 ? String(localized: "\(rejectedPhotos) fotos sem pessoas ficaram de fora")
            : focus.people.isEmpty ? (album.photos.isEmpty ? String(localized: "Importe as primeiras fotos")
                                                           : String(localized: "Ninguém nomeado ainda"))
            : nil
        if let message {
            HStack(spacing: 8) {
                if analysisRun != nil && remaining > 0 { ProgressView().controlSize(.small).tint(Elo.cream) }
                Text(message).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
            }
            .foregroundStyle(Elo.cream)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
            .background {
                Capsule().fill(.thinMaterial)
                Capsule().fill(Elo.panel.opacity(0.62))
            }
            .transition(.opacity)
        }
    }

    /// Por que a análise parou, quando há um motivo a contar (retomar fica no menu "…").
    private var analysisProblem: String? {
        switch analysisReport.modelError {
        case .missing: return String(localized: "Esta build precisa do AdaFace para analisar rostos.")
        case .invalid: return String(localized: "Falha ao carregar o modelo AdaFace.")
        case nil:
            if analysisReport.failed > 0 { return String(localized: "Houve uma falha ao analisar algumas fotos.") }
            if analysisReport.waitingForImage > 0 {
                return PhotoLibrary.canRead ? String(localized: "Abra as fotos na Galeria e tente de novo.")
                                            : String(localized: "Permita o acesso às fotos em Ajustes.")
            }
            return nil
        }
    }

    private func eloMenu(_ focus: FocusController) -> some View {
        let remaining = album.photos.count { $0.analysisVersion < FaceAnalyzer.analysisVersion }
        let chosen = focus.selected.count == 1 ? people.first { $0.id.uuidString == focus.selected[0] } : nil
        return Menu {
            Button("Renomear pessoa", systemImage: "pencil") { renameTarget = chosen }
                .disabled(chosen == nil)
            Button(reviewFacesTitle, systemImage: "person.crop.rectangle.stack") { panel = .faces }
                .disabled(unnamedCount == 0)
                .accessibilityIdentifier("albumReviewFaces")
            if remaining > 0 && analysisRun == nil {
                Button("Retomar análise das fotos", systemImage: "arrow.clockwise") { analysisRetry += 1 }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 20, height: 44).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(GlassButtonStyle())
        .accessibilityLabel("Mais opções")
    }

    private var selectionNames: String {
        selected.compactMap { id in
            people.first { $0.id.uuidString == id }.map { $0.isOwner ? String(localized: "Eu") : $0.name }
        }.joined(separator: ", ")
    }

    private func controls(photoCount: Int) -> some View {
        HStack(spacing: 10) {
            if selected.isEmpty {
                if unnamedCount > 0 {
                    Button(reviewFacesTitle, systemImage: "person.crop.rectangle.stack") { panel = .faces }
                        .buttonStyle(GlassButtonStyle())
                        .accessibilityIdentifier("albumReviewFaces")
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectionNames).font(.headline).lineLimit(1)
                    if incompatibleTap != nil {
                        Text("Sem fotos em comum nesta rede").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button("Ver rede", systemImage: "point.3.connected.trianglepath.dotted") {
                    setShowingConnections(true)
                }
                .buttonStyle(AccentButtonStyle())
                .disabled(photoCount == 0)
                .accessibilityIdentifier("albumConnections")
            }
        }
    }

    private func focusedControls(photoCount: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(selectionNames).font(.headline).lineLimit(1)
                Text("\(photoCount) fotos").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Voltar às pessoas", systemImage: "xmark") { setShowingConnections(false) }
                .labelStyle(.iconOnly)
                .buttonStyle(GlassButtonStyle())
                .accessibilityIdentifier("albumCloseConnections")
        }
        .glassPanel(cornerRadius: 22)
    }

    private func toggle(_ id: String) {
        let graph = FusionAlbumActions.graph(for: album)
        let next = graph.selection(selected, toggling: id)
        incompatibleTap = !selected.isEmpty && !selected.contains(id) && next == [id] ? UUID() : nil
        selected = next
        locatedPerson = nil
    }

    private func setShowingConnections(_ visible: Bool) {
        incompatibleTap = nil
        locatedPerson = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { showingConnections = visible }
    }

    private func header(canSearch: Bool) -> some View {
        HStack(spacing: 9) {
            if showingLibrary {
                Button("Voltar à rede", systemImage: "chevron.left") {
                    choosingPhotos = false
                    chosenPhotos = []
                    showingLibrary = false
                }
                    .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
            } else if let closeAlbum {
                Button("Voltar à árvore", systemImage: "chevron.left", action: closeAlbum)
                    .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name).font(.title(.title3)).lineLimit(1)
                Text(album.photoCountLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if canSearch && !showingLibrary {
                Button("Buscar na rede", systemImage: "magnifyingglass") {
                    locatedPerson = nil
                    panel = .search
                }
                .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                .accessibilityIdentifier("albumSearch")
            }
            if let elo, !showingLibrary { eloMenu(elo) }
            if !album.photos.isEmpty && !showingLibrary {
                Button("Todas as fotos", systemImage: "photo.on.rectangle.angled") { showingLibrary = true }
                    .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                    .accessibilityIdentifier("albumPhotoLibrary")
            }
            if showingLibrary && !album.photos.isEmpty {
                Button(choosingPhotos ? "Cancelar" : "Selecionar") {
                    withAnimation(.snappy) {
                        choosingPhotos.toggle()
                        chosenPhotos = []
                    }
                }
                .buttonStyle(GlassButtonStyle())
            }
            if !choosingPhotos {
                Button("Importar fotos", systemImage: "plus") { panel = .photos }
                    .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
            }
        }
        .padding(.horizontal, 18)
        .frame(height: Self.headerHeight)
        .padding(.top, landscape ? 12 : 0)      // deitado, longe da borda de cima
    }

    private func library(_ photos: [Photo]) -> some View {
        ScrollView {
            AlbumPolaroidGrid(photos: photos, namespace: photoTransition,
                              chosen: choosingPhotos ? chosenPhotos : nil) { photo in
                if choosingPhotos {
                    UISelectionFeedbackGenerator().selectionChanged()
                    let id = photo.localIdentifier
                    if chosenPhotos.contains(id) { chosenPhotos.remove(id) } else { chosenPhotos.insert(id) }
                } else {
                    open(photo, in: photos)
                }
            }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
        }
        .accessibilityIdentifier("albumLibraryGrid")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if choosingPhotos {
                HStack {
                    Text(chosenPhotos.isEmpty ? "Escolha as fotos"
                         : chosenPhotos.count == 1 ? "1 foto escolhida" : "\(chosenPhotos.count) fotos escolhidas")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Tirar da rede", systemImage: "minus.circle", role: .destructive) { confirmingRemoval = true }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(chosenPhotos.isEmpty)
                .confirmationDialog(chosenPhotos.count == 1 ? "Tirar esta foto da rede?" : "Tirar \(chosenPhotos.count) fotos da rede?",
                                    isPresented: $confirmingRemoval, titleVisibility: .visible) {
                    Button("Tirar da rede", role: .destructive) {
                        actions.removePhotos(chosenPhotos, from: album)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        chosenPhotos = []
                        choosingPhotos = false
                        undoNotice = UUID()
                    }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text(FusionAlbumActions.removalMessage(chosenPhotos, in: album))
                }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// O que o visualizador pode fazer com as fotos desta rede.
    private var photoEditing: PhotoEditing {
        PhotoEditing(
            warning: { FusionAlbumActions.removalMessage($0, in: album) },
            remove: { ids, showUndoInAlbum in
                actions.removePhotos(ids, from: album)
                if showUndoInAlbum { undoNotice = UUID() }
            },
            replace: { actions.replacePhoto($0, with: $1, in: album) },
            date: { id in album.photos.first { $0.localIdentifier == id }?.date }
        )
    }

    @ViewBuilder private var analysisStatus: some View {
        let total = album.photos.count
        let remaining = album.photos.count { $0.analysisVersion < FaceAnalyzer.analysisVersion }
        if analysisRun != nil, remaining > 0 {
            ProgressView(value: Double(total - remaining), total: Double(total)) {
                Text("\(total - remaining) de \(total) fotos analisadas")
            }
            .tint(BotanicalStyle.accent)
            .font(.footnote)
            .padding(.vertical, 4)
        } else if remaining > 0 {
            pendingAnalysis(remaining)
        }
        if rejectedPhotos > 0 {
            Text("\(rejectedPhotos) fotos sem pessoas ficaram de fora.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func pendingAnalysis(_ remaining: Int) -> some View {
        VStack(spacing: 6) {
            Text("\(remaining) fotos aguardando análise")
            switch analysisReport.modelError {
            case .missing:
                Text("Esta build precisa do AdaFace para analisar rostos.")
            case .invalid:
                Text("Falha ao carregar o modelo AdaFace.")
            case nil:
                if analysisReport.failed > 0 {
                    Text("Houve uma falha ao analisar algumas fotos.")
                } else if analysisReport.waitingForImage > 0 {
                    if PhotoLibrary.canRead { Text("Abra as fotos na Galeria e tente de novo.") }
                    else { Text("Permita o acesso às fotos em Ajustes.") }
                }
                Button("Retomar análise das fotos", systemImage: "arrow.clockwise") { analysisRetry += 1 }
                    .buttonStyle(GlassButtonStyle())
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .padding(.vertical, 4)
    }

    private var nameOfSelection: String? {
        people.first { $0.id.uuidString == selected.first }?.name
    }

    private func analyze() async {
        guard album.photos.contains(where: { $0.analysisVersion < FaceAnalyzer.analysisVersion }) else { return }
        let run = UUID()
        analysisRun = run
        defer { if analysisRun == run { analysisRun = nil } }
        guard let report = try? await actions.analyzePickedPhotos(in: album),
              !Task.isCancelled, analysisRun == run else { return }
        analysisReport = report
        if report.rejected > 0 {
            rejectedPhotos = report.rejected
            undoNotice = UUID()
        }
    }

    private func open(_ photo: Photo, in photos: [Photo]) {
        openedPhoto = PhotoFocus(id: photo.localIdentifier, ids: photos.map(\.localIdentifier),
                                 dates: FusionPreview.dates(for: photos))
    }

    private func didName(_ person: Person, before: AlbumGraph) {
        let id = person.id.uuidString
        if !before.nodeIDs.contains(id), !person.isOwner, !reduceMotion,
           FusionAlbumActions.graph(for: album).nodeIDs.contains(id) {
            if panel != nil { pendingGrowth = id }
            else { growing = id }
        }
        undoNotice = UUID()
    }

    private func playPendingGrowth() {
        guard let id = pendingGrowth else { return }
        pendingGrowth = nil
        if FusionAlbumActions.graph(for: album).nodeIDs.contains(id) {
            growing = id
            undoNotice = UUID()
        }
    }
}

private struct AlbumPersonSearch: View {
    let people: [Person]
    let locate: (Person) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool
    @State private var query = ""

    private func name(_ person: Person) -> String { person.isOwner ? String(localized: "Eu") : person.name }

    private var matches: [Person] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.filter { term.isEmpty || name($0).localizedStandardContains(term) }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 4) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Nome", text: $query)
                        .focused($typing)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("albumSearchInput")
                }
                .glassPanel(cornerRadius: 18)
                .padding(.horizontal, 18)
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(matches) { person in
                        Button { locate(person) } label: {
                            HStack {
                                Text(name(person))
                                Spacer()
                                Image(systemName: "scope").foregroundStyle(BotanicalStyle.accent)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Localiza a pessoa na rede")
                        .accessibilityIdentifier("albumSearchResult")
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .padding(.top, 10)
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle("Pessoas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
            }
        }
        .task { typing = true }
        .presentationDetents([.medium, .large])
    }
}
