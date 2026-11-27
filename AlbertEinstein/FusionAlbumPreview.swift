#if DEBUG
import RedeKit
import SwiftData
import SwiftUI

struct FusionAlbumPreview: View {
    static let headerHeight: CGFloat = 54

    let album: Album
    var forestNetworkHeight: CGFloat? = nil
    var closeAlbum: (() -> Void)? = nil
    var focusChanged: (Bool) -> Void = { _ in }
    var presentationChanged: (Bool) -> Void = { _ in }

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var people: [Person]
    @State private var undoNotice: UUID?
    @State private var growing: String?
    @State private var pendingGrowth: String?
    @State private var selected: [String] = []
    @State private var showingConnections = false
    @State private var openedPhoto: PhotoFocus?
    @State private var panel: Panel?
    @State private var analysisRun: UUID?
    @State private var analysisRetry = 0
    @State private var rejectedPhotos = 0
    @Namespace private var photoTransition

    #if targetEnvironment(simulator)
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

    private enum Panel: String, Identifiable {
        case photos, faces
        var id: Self { self }
    }

    private var actions: FusionAlbumActions { .init(context: context, people: people) }
    private var showsForest: Bool { forestNetworkHeight != nil }
    private var obscured: Bool { openedPhoto != nil || panel != nil }
    private var unnamedCount: Int { album.photos.flatMap(\.faces).count { !$0.isDeleted && $0.person == nil } }

    var body: some View {
        let graph = FusionAlbumActions.graph(for: album)
        let visibleIDs = graph.photoIDs(containingAll: selected)
        let photos = album.orderedPhotos.filter { visibleIDs?.contains($0.localIdentifier) ?? true }
        let sharedPhotos = graph.sharedPhotos(containingAll: selected)
        let request = AnalysisRequest(ids: album.orderedPhotos.map(\.localIdentifier), retry: analysisRetry)

        VStack(spacing: 0) {
            if let closeAlbum { header(close: closeAlbum) }
            FusionNetworkPreview(
                photos: album.photos, personOrder: album.personOrder, graph: graph, growing: growing,
                selected: $selected, isVisible: !obscured, showsForest: showsForest,
                showsConnections: showingConnections
            ) { id in
                let sharedIDs = Set(sharedPhotos.map(\.id))
                let shared = photos.filter { sharedIDs.contains($0.localIdentifier) }
                if let photo = shared.first(where: { $0.localIdentifier == id }) { open(photo, in: shared) }
            }
            .frame(height: forestNetworkHeight ?? 300)
            .padding(.horizontal, 18)

            ScrollView {
                VStack(spacing: 10) {
                    if unnamedCount > 0 || !sharedPhotos.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { networkActions(hasSharedPhotos: !sharedPhotos.isEmpty) }
                            VStack(spacing: 8) { networkActions(hasSharedPhotos: !sharedPhotos.isEmpty) }
                        }
                    }
                    photoFilter(graph, count: photos.count)
                    if !photos.isEmpty {
                        AlbumPolaroidFan(photos: photos, selection: selected, namespace: photoTransition) { photo in
                            open(photo, in: photos)
                        }
                    } else if selected.count > 1 {
                        Text("Nenhuma foto em comum").font(.footnote).foregroundStyle(.secondary)
                    }
                    analysisStatus
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
        .background {
            if !showsForest { BotanicalPaper().ignoresSafeArea() }
        }
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !showsForest {
                Text("\(album.photos.count) de \(Album.capacity) fotos").font(.caption).foregroundStyle(.secondary)
                Button("Juntar fotos", systemImage: "plus") { panel = .photos }.labelStyle(.iconOnly)
            }
        }
        .sheet(item: $panel, onDismiss: playPendingGrowth) { route in
            AlbumAddition(album: album, searchName: selected.count == 1 ? nameOfSelection : nil,
                          startsWithPeople: route == .faces) { person in
                if let person { didName(person, before: graph) }
                else { undoNotice = UUID() }
            }
        }
        .fullScreenCover(item: $openedPhoto) { photo in
            PhotoPresentation(sourceID: photo.id, namespace: photoTransition) { close in
                PhotoViewer(ids: photo.ids, dates: photo.dates, initialID: photo.id, thumbnails: [:],
                            polaroid: true, select: { _ in }, close: close)
            }
        }
        .onChange(of: graph.photoIDsByPerson.keys.sorted()) {
            selected.removeAll { graph.photoIDsByPerson[$0] == nil }
        }
        .onChange(of: sharedPhotos.isEmpty) {
            if sharedPhotos.isEmpty { showingConnections = false }
        }
        .onChange(of: selected, initial: true) { focusChanged(!selected.isEmpty) }
        .onChange(of: obscured, initial: true) { presentationChanged(obscured) }
        .task(id: request) { await analyze() }
        #if targetEnvironment(simulator)
        .task(id: unnamedCount) {
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: "demoAlbumNaming"), defaults.bool(forKey: "demoAlbumAnimation"),
                  !replayedDemo, let ask = await FusionAlbumActions.asks(for: album, people: people).first,
                  !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            replayedDemo = true
            if let person = actions.name(ask.faces, as: "Ana", in: album) { didName(person, before: graph) }
        }
        .task {
            guard !ranPresentationDemo else { return }
            ranPresentationDemo = true
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: "demoAlbumNaming") else { return }
            if defaults.bool(forKey: "demoAlbumPicker") { panel = .photos }
            if defaults.bool(forKey: "demoForestFocus"), let id = album.personOrder.first(where: graph.nodeIDs.contains) {
                try? await Task.sleep(for: .milliseconds(1_250))
                if !Task.isCancelled { selected = [id] }
            }
            if defaults.bool(forKey: "demoAlbumFocus") {
                try? await Task.sleep(for: .milliseconds(550))
                let selection = graph.photoIDs(containingAll: selected)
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

    @ViewBuilder
    private func networkActions(hasSharedPhotos: Bool) -> some View {
        if unnamedCount > 0 {
            Button("Revisar rostos (\(unnamedCount))", systemImage: "person.crop.rectangle.stack") {
                panel = .faces
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityIdentifier("albumReviewFaces")
        }
        if hasSharedPhotos {
            Button(showingConnections ? "Recolher conexões" : "Ver conexões",
                   systemImage: showingConnections ? "point.3.filled.connected.trianglepath.dotted"
                       : "point.3.connected.trianglepath.dotted") {
                showingConnections.toggle()
            }
            .buttonStyle(GlassButtonStyle())
            .foregroundStyle(showingConnections ? BotanicalStyle.accent : BotanicalStyle.ink)
            .accessibilityIdentifier("albumConnections")
        }
    }

    private func header(close: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button("Voltar à árvore", systemImage: "chevron.left", action: close)
                .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
            Text(album.name).font(.title(.title3)).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(album.photos.count) de \(Album.capacity) fotos")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button("Juntar fotos", systemImage: "plus") { panel = .photos }
                .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
        }
        .padding(.horizontal, 18)
        .frame(height: Self.headerHeight)
    }

    @ViewBuilder private func photoFilter(_ graph: AlbumGraph, count: Int) -> some View {
        let present = people.filter { graph.photoIDsByPerson[$0.id.uuidString] != nil }
        let owner = present.first(where: \.isOwner)
        let available = present.filter { !selected.contains($0.id.uuidString) }
        if !selected.isEmpty || owner != nil {
            HStack(spacing: 8) {
                if selected.count > 1 {
                    Text("\(count) fotos em comum").font(.headline)
                } else if let current = present.first(where: { $0.id.uuidString == selected.first }) {
                    if current.isOwner { Text("\(count) fotos com você").font(.headline) }
                    else { Text("\(count) fotos com \(current.name)").font(.headline) }
                }
                Spacer(minLength: 4)
                if !selected.isEmpty, !available.isEmpty {
                    Menu {
                        ForEach(available) { person in
                            Button(person.isOwner ? String(localized: "Eu") : person.name) {
                                selected.append(person.id.uuidString)
                            }
                        }
                    } label: {
                        Label("Adicionar pessoa ao foco", systemImage: "person.badge.plus")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    .glassEffect(.regular, in: .circle)
                }
                if let owner, selected.isEmpty || selected == [owner.id.uuidString] {
                    let isSelected = selected == [owner.id.uuidString]
                    Button("Eu", systemImage: "person.crop.circle") {
                        selected = isSelected ? [] : [owner.id.uuidString]
                    }
                    .buttonStyle(GlassButtonStyle())
                    .foregroundStyle(isSelected ? BotanicalStyle.accent : BotanicalStyle.ink)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                if !selected.isEmpty {
                    Button("Limpar foco", systemImage: "xmark") { selected = [] }
                        .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                }
            }
            .padding(.horizontal, 8)
        }
    }

    @ViewBuilder private var analysisStatus: some View {
        let remaining = album.photos.count { $0.analysisVersion < FaceAnalyzer.analysisVersion }
        if analysisRun != nil {
            ProgressView("Analisando as fotos escolhidas").font(.footnote).padding(.vertical, 4)
        } else if remaining > 0 {
            Button("Retomar análise das fotos", systemImage: "arrow.clockwise") { analysisRetry += 1 }
                .buttonStyle(GlassButtonStyle())
        }
        if rejectedPhotos > 0 {
            Text("\(rejectedPhotos) fotos sem pessoas ficaram de fora.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var nameOfSelection: String? {
        people.first { $0.id.uuidString == selected.first }?.name
    }

    private func analyze() async {
        guard album.photos.contains(where: { $0.analysisVersion < FaceAnalyzer.analysisVersion }) else { return }
        let run = UUID()
        analysisRun = run
        defer { if analysisRun == run { analysisRun = nil } }
        guard let rejected = try? await actions.analyzePickedPhotos(in: album),
              !Task.isCancelled, analysisRun == run else { return }
        if rejected > 0 {
            rejectedPhotos = rejected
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
#endif
