import PhotosUI
import SwiftData
import SwiftUI

/// The designers' forest and the local SwiftData albums share this preview.
struct FusionPreview: View {
    #if DEBUG
    private static let cleanStoreKey = "useFusionDevelopmentStore"

    static var storeConfiguration: ModelConfiguration? {
        #if targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "demoAlbumNaming") {
            return ModelConfiguration(isStoredInMemoryOnly: true)
        }
        #endif
        let defaults = UserDefaults.standard
        if let value = ProcessInfo.processInfo.arguments.drop(while: { $0 != "-fusionDevelopmentStore" }).dropFirst().first {
            if value == "YES" { defaults.set(true, forKey: cleanStoreKey) }
            if value == "NO" { defaults.set(false, forKey: cleanStoreKey) }
        }
        return defaults.bool(forKey: cleanStoreKey) ? ModelConfiguration("FusionDevelopment") : nil
    }
    #endif

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Tree.createdAt) private var trees: [Tree]
    @State private var archive = BotanicalTreeArchive()
    @State private var planting = false
    @State private var creating = false
    @State private var selectedTree: Tree?
    @State private var openedAlbum: Album?
    @State private var initialImport: FusionAlbumActions.ImportResult?
    @State private var forestInFocus = false
    @State private var albumObscured = false
    @State private var albumHub: AlbumNetworkHub?
    @State private var drop: ForestDrop?
    @State private var shaking: Task<Void, Never>?
    @State private var fallenPhoto: ForestPhotoReference?
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoAlbum: Album?
    #endif
    @State private var couldNotPrepare = false
    @State private var airPlay = AirPlayPresentation()

    var body: some View {
        Group {
            if #available(iOS 27.0, *), airPlay.isOpen {
                AirPlayController(presentation: airPlay)
                    .sceneAccessory {
                        ExternalNonInteractiveAccessory { AirPlayDisplay(presentation: airPlay) }
                    }
            } else {
                mainContent
            }
        }
        .preferredColorScheme(.dark)
        .tint(BotanicalStyle.ink)
        .task {
            do {
                try Album.prepareLegacyTrees(in: context)
                #if DEBUG
                if UserDefaults.standard.bool(forKey: Self.cleanStoreKey) {
                    try Album.repairDuplicateMemberships(in: context)
                }
                #endif
                #if DEBUG && targetEnvironment(simulator)
                if demoAlbum == nil { demoAlbum = try await FusionChecks.runIfRequested(in: context) }
                if let demoAlbum, !standaloneDemo {
                    selectedTree = demoAlbum.tree
                    let defaults = UserDefaults.standard
                    if defaults.bool(forKey: "demoForestOpen") { open(demoAlbum) }
                    if defaults.bool(forKey: "demoForestDrop") { shake() }
                }
                #endif
            } catch {
                couldNotPrepare = true
            }
        }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            #if DEBUG && targetEnvironment(simulator)
            let defaults = UserDefaults.standard
            guard !defaults.bool(forKey: "demoAlbumNaming"), !defaults.bool(forKey: "fusionCheckMigration") else { return }
            #endif
            for await _ in PhotoLibrary.changes() { await GalleryReconciler.reconcile(in: context) }
        }
        .onChange(of: phase, initial: true) {
            if phase == .active { GalleryHunt.shared.activate() }
            if phase == .background { GalleryHunt.shared.suspend() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .fusionDeviceDidShake)) { _ in shake() }
        .alert("Não foi possível preparar suas redes.", isPresented: $couldNotPrepare) { Button("OK") {} }
    }

    @ViewBuilder private var mainContent: some View {
        #if DEBUG && targetEnvironment(simulator)
        if standaloneDemo {
            NavigationStack {
                if let demoAlbum { FusionAlbumPreview(album: demoAlbum) }
                else { Color.black.ignoresSafeArea() }
            }
        } else {
            forest
        }
        #else
        forest
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var standaloneDemo: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "demoAlbumNaming") && !defaults.bool(forKey: "demoFusionForest")
    }
    #endif

    private var forest: some View {
        GeometryReader { geometry in
            let visible = geometry.frame(in: .global)
            let hub = albumHub ?? AlbumNetworkHub(
                position: CGPoint(x: visible.midX, y: visible.minY + FusionAlbumPreview.headerHeight + 44), diameter: 63
            )
            ZStack {
                ForestSceneView(
                    trees: trees.enumerated().map { ForestTreeInfo(tree: $0.element, index: $0.offset) },
                    selectedID: selectedTree?.persistentModelID, drop: drop,
                    nightID: openedAlbum?.tree?.persistentModelID, hubInWindow: hub.position,
                    hubDiameter: hub.diameter, isInFocus: forestInFocus,
                    animates: phase == .active && !planting && !creating && !albumObscured && fallenPhoto == nil,
                    onSelect: { id in select(trees.first { $0.persistentModelID == id }) },
                    onOpenPhoto: { fallenPhoto = $0 }
                )
                .ignoresSafeArea()
                .allowsHitTesting(openedAlbum == nil)
                if let openedAlbum {
                    FusionAlbumPreview(
                        album: openedAlbum, showsForest: true, closeAlbum: closeAlbum, initialImport: initialImport,
                        focusChanged: { forestInFocus = $0 }, presentationChanged: { albumObscured = $0 },
                        hubChanged: { albumHub = $0 }
                    )
                    .id(openedAlbum.persistentModelID)
                    .transition(.opacity)
                } else {
                    forestControls.transition(.opacity)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $planting) {
            PlantTreeSheet(archive: archive) { name, species in
                let tree = Tree(name: name, species: species.rawValue)
                tree.didPrepareAlbums = true
                context.insert(tree)
                context.processPendingChanges()
                context.undoManager?.setActionName(String(localized: "Plantar"))
                select(tree)
            }
        }
        .sheet(isPresented: $creating) {
            if let selectedTree {
                NewFusionAlbum(tree: selectedTree) { album, imported in
                    creating = false
                    open(album, imported: imported)
                }
            }
        }
        .fullScreenCover(item: $fallenPhoto) { photo in
            if let album = selectedTree?.albums.first(where: { $0.persistentModelID == photo.albumID }) {
                let photos = album.orderedPhotos
                PhotoViewer(
                    ids: photos.map(\.localIdentifier), dates: Self.dates(for: photos),
                    initialID: photo.photoID, thumbnails: [:], polaroid: true,
                    select: { _ in }, close: { fallenPhoto = nil }
                )
            }
        }
    }

    private var forestControls: some View {
        VStack(spacing: 0) {
            HStack {
                if let selectedTree {
                    Button("Voltar à floresta", systemImage: "chevron.left") { select(nil) }
                        .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                    Text(selectedTree.name).font(.title(.title2)).lineLimit(1)
                } else {
                    Text("Floresta").font(.title(.largeTitle)).lineLimit(1)
                }
                Spacer(minLength: 8)
                if #available(iOS 27.0, *) {
                    Button("AirPlay", systemImage: "airplay.video") {
                        shaking?.cancel()
                        drop = nil
                        airPlay.start(with: trees)
                    }
                    .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                }
                if !trees.isEmpty, selectedTree == nil {
                    Menu {
                        Section("Minhas árvores") {
                            ForEach(trees) { tree in
                                Button(tree.name) { select(tree) }
                            }
                        }
                    } label: {
                        Label("Minhas árvores", systemImage: "tree")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    .glassEffect(.regular, in: .circle)
                }
                if selectedTree == nil && !trees.isEmpty {
                    Button("Plantar", systemImage: "plus") { planting = true }
                        .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .shadow(color: .black.opacity(0.7), radius: 12)
            Spacer(minLength: 0)
            if let selectedTree {
                treePanel(selectedTree)
            } else if trees.isEmpty {
                Button("Plantar a primeira árvore", systemImage: "leaf.fill") { planting = true }
                    .buttonStyle(AccentButtonStyle())
            } else {
                Text("Toque numa árvore para abrir")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 15).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .padding(.bottom, 16)
    }

    private func treePanel(_ tree: Tree) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Nova rede", systemImage: "plus") { creating = true }
                    .buttonStyle(AccentButtonStyle())
                Spacer(minLength: 6)
                if tree.albums.contains(where: { !$0.photos.isEmpty }) {
                    Button("Sacudir", systemImage: "waveform") { shake() }
                        .buttonStyle(GlassButtonStyle())
                }
            }
            if !tree.albums.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(tree.albums.sorted { $0.createdAt > $1.createdAt }) { album in
                            Button { open(album) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Image(systemName: "point.3.connected.trianglepath.dotted")
                                        .foregroundStyle(BotanicalStyle.accent)
                                        .accessibilityHidden(true)
                                    Text(album.name).font(.title(.headline)).lineLimit(1)
                                    Text("\(album.photos.count) fotos").font(.footnote).foregroundStyle(.secondary)
                                }
                                .frame(width: 120, alignment: .leading)
                                .glassPanel(cornerRadius: 16)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .glassPanel()
        .padding(.horizontal, 18)
    }

    private func select(_ tree: Tree?) {
        shaking?.cancel()
        drop = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { selectedTree = tree }
    }

    private func open(_ album: Album, imported: FusionAlbumActions.ImportResult? = nil) {
        shaking?.cancel()
        drop = nil
        forestInFocus = false
        albumHub = nil
        initialImport = imported
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { openedAlbum = album }
    }

    private func closeAlbum() {
        forestInFocus = false
        albumObscured = false
        albumHub = nil
        initialImport = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { openedAlbum = nil }
    }

    private func shake() {
        guard let tree = selectedTree, openedAlbum == nil, !planting, !creating, fallenPhoto == nil else { return }
        var seen = Set<String>()
        let pool = tree.albums.flatMap { album in album.photos.map { (album, $0) } }
            .shuffled().filter { seen.insert($0.1.localIdentifier).inserted }
        guard !pool.isEmpty else { return }
        let sample = pool.prefix(6)
        shaking?.cancel()
        shaking = Task {
            let images = await withTaskGroup(of: (String, UIImage?).self) { group in
                for (_, photo) in sample {
                    let id = photo.localIdentifier
                    group.addTask {
                        let image = await PhotoLibrary.image(for: id, size: CGSize(width: 270, height: 270),
                                                             contentMode: .aspectFill, read: .local)
                        return (id, image)
                    }
                }
                var images: [String: UIImage] = [:]
                for await (id, image) in group { images[id] = image }
                return images
            }
            guard selectedTree == tree, openedAlbum == nil, !Task.isCancelled else { return }
            var cards: [ForestDrop.Card] = []
            for (album, photo) in sample {
                let id = photo.localIdentifier
                let size = CGSize(width: 124, height: 124)
                let frame = AlbumPolaroidFrame(date: photo.date, photoSize: size,
                                               noteData: photo.polaroidNote) {
                    if let image = images[id] { Image(uiImage: image).resizable().scaledToFill().frame(width: size.width, height: size.height) }
                    else { PhotoPlaceholder() }
                }
                let renderer = ImageRenderer(content: frame)
                renderer.scale = 1.5
                if let texture = renderer.uiImage {
                    cards.append(.init(ref: .init(albumID: album.persistentModelID, photoID: id), image: texture))
                }
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            drop = ForestDrop(treeID: tree.persistentModelID, photos: cards)
        }
    }

    static func dates(for photos: [Photo]) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: photos.compactMap { photo in photo.date.map { (photo.localIdentifier, $0) } })
    }
}

extension Notification.Name {
    static let fusionDeviceDidShake = Notification.Name("fusionDeviceDidShake")
}

private struct NewFusionAlbum: View {
    let tree: Tree
    let created: (Album, FusionAlbumActions.ImportResult) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var people: [Person]
    @State private var name = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var notice: LocalizedStringKey?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nome da rede", text: $name)
                PhotosPicker(selection: $picked, maxSelectionCount: Album.photoLimit,
                             matching: .all(of: [.images, .not(.screenshots)]), photoLibrary: .shared()) {
                    Label("Escolher fotos", systemImage: "photo.on.rectangle")
                }
                Text("\(picked.count) de \(Album.photoLimit) fotos").foregroundStyle(.secondary)
                if let notice { Text(notice).foregroundStyle(.secondary) }
                if importing { ProgressView("Trazendo fotos") }
            }
            .navigationTitle("Nova rede")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(importing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Criar rede") { Task { await create() } }
                        .disabled(picked.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || importing)
                }
            }
            .disabled(importing)
            .interactiveDismissDisabled(importing)
        }
    }

    private func create() async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        notice = nil
        guard await PhotoLibrary.requestAccess() else {
            notice = "Permita o acesso às fotos em Ajustes."
            return
        }
        do {
            let actions = FusionAlbumActions(context: context, people: people)
            let photos = try actions.pickedPhotos(picked.compactMap(\.itemIdentifier))
            guard let result = actions.createAlbum(name, in: tree, photos: photos) else {
                notice = "Nenhuma foto pôde entrar na rede."
                return
            }
            created(result.album, result.imported)
        } catch {
            notice = "Não foi possível trazer as fotos."
        }
    }
}
