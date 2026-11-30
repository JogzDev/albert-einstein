import Combine
import PhotosUI
import SwiftData
import SwiftUI

/// The designers' forest and the local SwiftData albums share this preview.
struct FusionPreview: View {
    private static let cleanStoreKey = "useFusionDevelopmentStore"

    static var storeConfiguration: ModelConfiguration? {
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "demoAlbumNaming") {
            return ModelConfiguration(isStoredInMemoryOnly: true)
        }
        #endif
        let defaults = UserDefaults.standard
        #if DEBUG
        if let value = ProcessInfo.processInfo.arguments.drop(while: { $0 != "-fusionDevelopmentStore" }).dropFirst().first {
            if value == "YES" { defaults.set(true, forKey: cleanStoreKey) }
            if value == "NO" { defaults.set(false, forKey: cleanStoreKey) }
        }
        #endif
        return defaults.bool(forKey: cleanStoreKey) ? ModelConfiguration("FusionDevelopment") : nil
    }

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Tree.createdAt) private var trees: [Tree]
    @State private var archive = BotanicalTreeArchive()
    @State private var planting = false
    @State private var creating = false
    @State private var selectedTree: Tree?
    @State private var openedAlbum: Album?
    @State private var forestInFocus = false
    @State private var albumObscured = false
    @State private var albumHub: AlbumNetworkHub?
    @State private var drop: ForestDrop?
    @State private var shaking: Task<Void, Never>?
    @State private var fallenPhoto: ForestPhotoReference?
    @State private var demoAlbum: Album?
    @State private var couldNotPrepare = false
    @State private var airPlay = AirPlayPresentation()
    @State private var focus = FocusController()
    /// Tela de abertura enquanto a rede é ensaiada escondida (ver `rehearseNetwork`).
    @State private var warming = true
    @State private var frameRequest: ForestFrameRequest? = ForestFrameRequest()
    // floresta: hora, tempo e som
    @AppStorage(AppSettings.appearanceKey) private var appearance = "clock"
    @AppStorage(AppSettings.useLocalWeatherKey) private var useLocalWeather = false
    @AppStorage(AppSettings.weatherEffectsKey) private var weatherEffects = false
    @AppStorage(AppSettings.soundKey) private var soundOn = true
    @AppStorage(AppSettings.ambienceVolumeKey) private var ambienceVolume = AppSettings.defaultAmbienceVolume
    @AppStorage(AppSettings.effectsVolumeKey) private var effectsVolume = AppSettings.defaultEffectsVolume
    @State private var clockNow = Date()
    @State private var location = ForestLocation()
    @State private var report: ForestWeather?
    @State private var reportPlace: ForestPlace?
    @AppStorage(AppSettings.motionReactiveKey) private var motionReactive = true
    // telas abertas pelos botões
    @State private var panel: Panel?
    @State private var renaming: Album?
    @State private var renameText = ""
    @State private var deletingAlbum: Album?
    @State private var forestFull = false
    private static let maxTrees = 10

    private enum Panel: Identifiable {
        case people, treePeople(Tree), settings, editTree(Tree)

        var id: String {
            switch self {
            case .people: "people"
            case .treePeople: "treePeople"
            case .settings: "settings"
            case .editTree: "editTree"
            }
        }
    }

    private var light: ForestLight {
        switch appearance {
        case "night": return .night
        case "light": return .day
        case "system":
            let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
            return screen?.traitCollection.userInterfaceStyle == .dark ? .night : .day
        default: return .solar(at: clockNow, place: location.place)
        }
    }

    private var weather: ForestWeather? {
        guard weatherEffects, reportPlace == location.place, let report,
              abs(clockNow.timeIntervalSince(report.fetchedAt)) < 45 * 60 else { return nil }
        return report
    }

    private struct WeatherRefresh: Equatable {
        let active: Bool
        let place: ForestPlace
    }

    var body: some View {
        Group {
            if #available(iOS 27.0, *), airPlay.isOpen {
                AirPlayController(presentation: airPlay)
                    .sceneAccessory {
                        ExternalNonInteractiveAccessory { AirPlayDisplay(presentation: airPlay) }
                    }
            } else if standaloneDemo {
                NavigationStack {
                    if let demoAlbum { FusionAlbumPreview(album: demoAlbum) }
                    else { Color.black.ignoresSafeArea() }
                }
            } else {
                launchingForest
            }
        }
        .preferredColorScheme(.dark)
        .tint(BotanicalStyle.ink)
        .task {
            do {
                try Album.prepareLegacyTrees(in: context)
                #if DEBUG && targetEnvironment(simulator)
                if demoAlbum == nil { demoAlbum = try await FusionChecks.runIfRequested(in: context) }
                if let demoAlbum, !standaloneDemo {
                    selectedTree = demoAlbum.tree
                    let defaults = UserDefaults.standard
                    if defaults.bool(forKey: "demoForestOpen") { warming = false; open(demoAlbum) }
                    if defaults.bool(forKey: "demoForestDrop") { shake() }
                }
                #endif
            } catch {
                couldNotPrepare = true
            }
            await rehearseNetwork()
        }
        .onChange(of: phase, initial: true) {
            if phase == .active { GalleryHunt.shared.activate() }
            if phase == .background { GalleryHunt.shared.suspend() }
            if phase == .active {
                clockNow = Date()
                location.update(useLocation: useLocalWeather)
                SoundScape.shared.resume()
            } else if phase == .background {
                SoundScape.shared.pause()
            }
            updateMotionSensor()
        }
        .onChange(of: openedAlbum?.persistentModelID) { updateMotionSensor() }
        .onChange(of: airPlay.isOpen) { updateMotionSensor() }
        .onChange(of: motionReactive) { updateMotionSensor() }
        .onChange(of: soundOn, initial: true) { SoundScape.shared.configure(enabled: soundOn) }
        .onChange(of: ambienceVolume, initial: true) { SoundScape.shared.setAmbienceVolume(ambienceVolume) }
        .onChange(of: effectsVolume, initial: true) { SoundScape.shared.setEffectsVolume(effectsVolume) }
        .onChange(of: light.phase, initial: true) { SoundScape.shared.setNight(light.phase == .night) }
        .onChange(of: useLocalWeather) { location.update(useLocation: useLocalWeather) }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { clockNow = $0 }
        .task(id: WeatherRefresh(active: phase == .active && weatherEffects, place: location.place)) {
            // desligado: nem consulta o tempo
            guard phase == .active, weatherEffects, !standaloneDemo else { return }
            await refreshWeather(for: location.place)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fusionDeviceDidShake)) { _ in shake() }
        .alert("Não foi possível preparar suas redes.", isPresented: $couldNotPrepare) { Button("OK") {} }
    }

    private var standaloneDemo: Bool {
        #if DEBUG && targetEnvironment(simulator)
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "demoAlbumNaming") && !defaults.bool(forKey: "demoFusionForest")
        #else
        return false
        #endif
    }

    /// A floresta com a tela de abertura por cima enquanto a rede é ensaiada.
    private var launchingForest: some View {
        forest
            // no ensaio escondido a câmera pula direto, sem animação: nada se move quando a tela de abertura sai
            .environment(\.forestInstant, warming)
            .overlay { launchCover }
    }

    @ViewBuilder private var launchCover: some View {
        if warming || frameRequest != nil {
            ZStack {
                Color.black
                ProgressView().tint(.white)
            }
            .ignoresSafeArea()
            .transition(.opacity)
            .accessibilityLabel("Carregando a floresta")
        }
    }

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
                    network: openedAlbum == nil ? nil : focus.scene,
                    light: light, weather: weather,
                    animates: phase == .active && !planting && !creating && panel == nil && !albumObscured && fallenPhoto == nil,
                    onSelect: { id in select(trees.first { $0.persistentModelID == id }) },
                    onOpenPhoto: { fallenPhoto = $0 },
                    frameRequest: frameRequest,
                    onFrameReady: finishForestReveal
                )
                .ignoresSafeArea()
                .allowsHitTesting(openedAlbum == nil)
                if openedAlbum == nil, let weather {
                    Group {
                        if weather.precipitation != .none { ForestPrecipitation(weather: weather) }
                        if weather.thunder { ForestLightning(reduceMotion: reduceMotion) }
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                if let openedAlbum {
                    FusionAlbumPreview(
                        album: openedAlbum, showsForest: true, closeAlbum: closeAlbum,
                        focusChanged: { forestInFocus = $0 }, presentationChanged: { albumObscured = $0 },
                        hubChanged: { albumHub = $0 }, elo: focus
                    )
                    .id(openedAlbum.persistentModelID)
                    .transition(.opacity)
                } else {
                    forestControls.transition(.opacity)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onChange(of: weather?.precipitation == .rain || weather?.precipitation == .hail, initial: true) { _, raining in
            SoundScape.shared.setRain(raining ? Float(0.35 + 0.65 * (weather?.intensity ?? 0.5)) : 0)
        }
        .sheet(isPresented: $planting) {
            ForestTreeEditor { name, hex, shape, date in plant(name, hex: hex, shape: shape, date: date) }
        }
        .sheet(item: $panel) { panel in
            switch panel {
            case .people: ForestPeopleSheet()
            case .treePeople(let tree): PeopleSection(tree: tree)
            case .settings: ForestSettingsSheet(locationMessage: location.message)
            case .editTree(let tree):
                ForestTreeEditor(editing: tree, onDelete: { delete(tree) }) { name, hex, shape, _ in
                    tree.name = name
                    tree.colorHex = Int(hex)
                    tree.shape = shape.rawValue
                }
            }
        }
        .alert("Renomear rede", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nome", text: $renameText)
            Button("Salvar") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { renaming?.name = name }
                renaming = nil
            }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Excluir esta rede?",
                            isPresented: Binding(get: { deletingAlbum != nil }, set: { if !$0 { deletingAlbum = nil } }),
                            titleVisibility: .visible, presenting: deletingAlbum) { album in
            Button("Excluir rede", role: .destructive) { delete(album) }
            Button("Cancelar", role: .cancel) {}
        } message: { album in
            Text("“\(album.name)” será apagada. As fotos continuam na Galeria.")
        }
        .alert("Floresta cheia", isPresented: $forestFull) {
            Button("Entendi", role: .cancel) {}
        } message: {
            Text("Sua floresta já tem \(Self.maxTrees) árvores, o máximo. Para plantar outra, exclua uma árvore.")
        }
        .sheet(isPresented: $creating) {
            if let selectedTree {
                NewFusionAlbum(tree: selectedTree) { album in
                    creating = false
                    open(album)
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

    /// Como no Elo: na floresta, Pessoas à esquerda e Ajustes à direita; na árvore, voltar, nome e editar.
    private var forestControls: some View {
        VStack(spacing: 0) {
            Group {
                if let selectedTree {
                    HStack(spacing: 12) {
                        topBarButton("chevron.left", label: "Voltar à floresta") { select(nil) }
                        Text(selectedTree.name)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .foregroundStyle(Elo.cream)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                            .frame(maxWidth: .infinity)
                            .accessibilityAddTraits(.isHeader)
                        topBarButton("pencil", label: "Editar árvore") { panel = .editTree(selectedTree) }
                    }
                } else {
                    HStack(spacing: 12) {
                        topBarButton("person.2", label: "Pessoas") { panel = .people }
                        Spacer(minLength: 0)
                        if #available(iOS 27.0, *) {
                            topBarButton("airplay.video", label: "AirPlay") {
                                shaking?.cancel()
                                drop = nil
                                airPlay.start(with: trees)
                            }
                        }
                        topBarButton("gearshape", label: "Ajustes") { panel = .settings }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            Spacer(minLength: 0)
            if let selectedTree {
                treePanel(selectedTree)
            } else {
                VStack(spacing: 12) {
                    if !trees.isEmpty {
                        Text("Toque numa árvore para abrir")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            // a cena 3D não é lida pelo VoiceOver: as árvores entram por aqui
                            .accessibilityActions {
                                ForEach(trees) { tree in Button("Abrir \(tree.name)") { select(tree) } }
                            }
                    }
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        if trees.count < Self.maxTrees { planting = true } else { forestFull = true }
                    } label: {
                        Text(trees.isEmpty ? "Plantar primeira árvore" : "Plantar nova árvore")
                            .font(.headline)
                            .foregroundStyle(Elo.cream)
                            .padding(.horizontal, 32)
                            .frame(minHeight: 50)
                            .eloRaisedControl(Capsule())
                    }
                    .buttonStyle(EloRaisedPressStyle())
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func topBarButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            SoundScape.shared.softTap()
            action()
        } label: {
            EloRoundIcon(symbol: symbol)
        }
        .buttonStyle(EloRaisedPressStyle())
        .accessibilityLabel(label)
    }

    private func treePanel(_ tree: Tree) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button { creating = true } label: {
                    Label("Nova rede", systemImage: "plus")
                        .font(.headline)
                        .foregroundStyle(Elo.cream)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .eloRaisedControl(Capsule())
                }
                .buttonStyle(EloRaisedPressStyle())
                Spacer(minLength: 0)
                if tree.albums.contains(where: { !$0.photos.isEmpty }) {
                    topBarButton("waveform", label: "Sacudir") { shake() }
                }
                topBarButton("person.2", label: "Pessoas desta árvore") { panel = .treePeople(tree) }
            }
            if !tree.albums.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(tree.albums.sorted { $0.createdAt > $1.createdAt }) { album in
                            Button { open(album) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Image(systemName: "point.3.connected.trianglepath.dotted")
                                        .foregroundStyle(Elo.leaf)
                                        .accessibilityHidden(true)
                                    Text(album.name).font(.headline).lineLimit(1)
                                    Text(album.photos.count == 1 ? "1 foto" : "\(album.photos.count) fotos")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                .frame(width: 120, alignment: .leading)
                                .glassPanel(cornerRadius: 16)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Renomear", systemImage: "pencil") { renameText = album.name; renaming = album }
                                Button("Excluir", systemImage: "trash", role: .destructive) { deletingAlbum = album }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .eloFloor(from: .bottom)
    }

    private func plant(_ name: String, hex: UInt32, shape: TreeShape, date: Date) {
        let tree = Tree(name: name)
        tree.createdAt = date
        tree.colorHex = Int(hex)
        tree.shape = shape.rawValue
        tree.didPrepareAlbums = true
        context.insert(tree)
        context.processPendingChanges()
        context.undoManager?.setActionName(String(localized: "Plantar"))
        frameRequest = ForestFrameRequest(waitsForSelectedTree: true)
        SoundScape.shared.bell()
        select(tree)
    }

    private func finishForestReveal(_ id: UUID) {
        guard frameRequest?.id == id else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { frameRequest = nil }
    }

    private func delete(_ tree: Tree) {
        select(nil)
        context.deleteTree(tree)
        context.processPendingChanges()
        context.undoManager?.setActionName(String(localized: "Apagar"))
    }

    private func delete(_ album: Album) {
        // carregadas antes de apagar: o "desfazer" do SwiftData precisa delas (ver `deleteTree`)
        _ = album.photos.count
        context.delete(album)
        context.processPendingChanges()
        deletingAlbum = nil
    }

    /// O sensor de movimento só fica ligado com uma rede aberta e a reação ativada.
    private func updateMotionSensor() {
        let wanted = phase == .active && openedAlbum != nil && !airPlay.isOpen && motionReactive
        // as duas chamadas podem se repetir sem efeito
        if wanted { ShakeMonitor.shared.start() } else { ShakeMonitor.shared.stop() }
    }

    private func refreshWeather(for place: ForestPlace) async {
        while !Task.isCancelled {
            let recent = report.map { abs($0.fetchedAt.timeIntervalSinceNow) < 10 * 60 } ?? false
            var failed = false
            if reportPlace != place || !recent {
                do {
                    let result = try await ForestWeather.fetch(for: place)
                    try Task.checkCancellation()
                    report = result
                    reportPlace = place
                } catch {
                    failed = true
                }
            }
            guard (try? await Task.sleep(for: .seconds(failed ? 120 : 600))) != nil else { return }
        }
    }

    private func select(_ tree: Tree?) {
        shaking?.cancel()
        drop = nil
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { selectedTree = tree }
    }

    private func open(_ album: Album) {
        shaking?.cancel()
        drop = nil
        forestInFocus = false
        albumHub = nil
        focus.close()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { openedAlbum = album }
    }

    /// Na primeira rede aberta em cada uso do app o SceneKit descarta os shaders e desenha um ou dois
    /// quadros em magenta. Da segunda vez em diante não acontece. Por isso, atrás da tela de abertura,
    /// a primeira rede é aberta e fechada uma vez, escondida, e a abertura de verdade já sai limpa.
    private func rehearseNetwork() async {
        defer { withAnimation(.easeOut(duration: 0.35)) { warming = false } }
        guard warming, openedAlbum == nil, !standaloneDemo, !couldNotPrepare,
              let album = trees.lazy.flatMap(\.albums).first(where: { !$0.photos.isEmpty })
                ?? trees.lazy.flatMap(\.albums).first else { return }
        var still = Transaction()
        still.disablesAnimations = true
        // a cena precisa já ter tamanho para montar a rede
        try? await Task.sleep(for: .milliseconds(350))
        withTransaction(still) { openedAlbum = album }
        try? await Task.sleep(for: .milliseconds(600))
        guard openedAlbum === album else { return }
        withTransaction(still) {
            focus.close()
            albumHub = nil
            forestInFocus = false
            albumObscured = false
            openedAlbum = nil
        }
        // um ou dois quadros da floresta já de volta, antes de a tela de abertura sumir
        try? await Task.sleep(for: .milliseconds(200))
    }

    private func closeAlbum() {
        forestInFocus = false
        albumObscured = false
        albumHub = nil
        focus.close()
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
                                                             contentMode: .aspectFit, read: .local)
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
                let faces = photo.faces.filter { !$0.isDeleted }.map(\.box)
                var print: UIImage?
                if let image = images[id] { print = await PolaroidImages.prepare(image, id: id, faces: faces) }
                guard selectedTree == tree, openedAlbum == nil, !Task.isCancelled else { return }
                let frame = Polaroid(width: 140, glossy: true, date: photo.date,
                                     text: PolaroidNote(data: photo.polaroidNote).text) {
                    if let print {
                        Image(uiImage: print).resizable().scaledToFill()
                    } else {
                        PhotoPlaceholder()
                    }
                }
                let renderer = ImageRenderer(content: frame)
                renderer.scale = 1.5
                if let texture = renderer.uiImage {
                    cards.append(.init(ref: .init(albumID: album.persistentModelID, photoID: id), image: texture))
                }
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            SoundScape.shared.rustleLeaves()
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
    let created: (Album) -> Void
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
            guard let album = actions.createAlbum(name, in: tree, photos: photos) else {
                notice = "Nenhuma foto pôde entrar na rede."
                return
            }
            created(album)
        } catch {
            notice = "Não foi possível trazer as fotos."
        }
    }
}
