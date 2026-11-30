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
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Celular deitado: os painéis de baixo viram uma coluna à direita.
    private var landscape: Bool { verticalSize == .compact }
    static let sideWidth: CGFloat = 340
    @State private var safeInsets = EdgeInsets()
    @State private var treePanelHeight: CGFloat = 0
    /// O que cobre a floresta com uma árvore em foco: a barra de cima e o painel (embaixo em pé,
    /// à direita deitado). A câmera enquadra a árvore no espaço que sobra.
    private var forestInsets: EdgeInsets {
        guard selectedTree != nil, openedAlbum == nil else { return EdgeInsets() }
        let top = safeInsets.top + 64
        return landscape
            ? EdgeInsets(top: top, leading: safeInsets.leading, bottom: safeInsets.bottom,
                         trailing: Self.sideWidth + safeInsets.trailing)
            : EdgeInsets(top: top, leading: 0, bottom: treePanelHeight + safeInsets.bottom, trailing: 0)
    }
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
    /// Tela de abertura enquanto o renderizador da rede é preparado.
    @State private var warming = true
    @State private var rehearsalTree: Tree?
    @State private var frameRequest: ForestFrameRequest? = ForestFrameRequest()
    @AppStorage(WelcomeSheet.seenKey) private var welcomeSeen = false
    @State private var welcoming = false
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
        .tint(BotanicalStyle.sage)      // botões de barra iguais ao OK dos Ajustes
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
            .environment(\.forestInstant, warming || frameRequest?.waitsForSelectedTree == false)
            .environment(\.forestInsets, forestInsets)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
            .overlay { launchCover }
            // boas-vindas só na primeira abertura, depois da tela de carregamento
            .onChange(of: isPreparingForest, initial: true) { _, loading in
                guard !loading, !welcomeSeen else { return }
                if trees.isEmpty { welcoming = true }
                else { welcomeSeen = true }
            }
            .sheet(isPresented: $welcoming, onDismiss: { welcomeSeen = true }) {
                WelcomeSheet { welcomeSeen = true; welcoming = false }
            }
    }

    private var isPreparingForest: Bool { warming || frameRequest != nil }

    @ViewBuilder private var launchCover: some View {
        if isPreparingForest {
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
            let nightTree = openedAlbum?.tree ?? rehearsalTree
            ZStack {
                ForestSceneView(
                    trees: trees.enumerated().map { ForestTreeInfo(tree: $0.element, index: $0.offset) },
                    selectedID: selectedTree?.persistentModelID, drop: drop,
                    nightID: nightTree?.persistentModelID, hubInWindow: hub.position,
                    hubDiameter: hub.diameter, isInFocus: forestInFocus,
                    network: nightTree == nil ? nil : focus.scene,
                    light: light, weather: weather,
                    animates: phase == .active && !welcoming && !planting && !creating && panel == nil && !albumObscured && fallenPhoto == nil,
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
    /// Deitado, o painel da árvore vira uma coluna à direita.
    @ViewBuilder private var forestControls: some View {
        if landscape, let selectedTree {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    forestTopBar
                    Spacer(minLength: 0)
                }
                treePanel(selectedTree, side: true)
                    .frame(width: Self.sideWidth)
            }
        } else {
            portraitControls
        }
    }

    private var forestTopBar: some View {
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
            // deitado a barra de status some: a margem de cima vira a do HIG
            .padding(.top, landscape ? 16 : 6)
    }

    private var portraitControls: some View {
        VStack(spacing: 0) {
            forestTopBar
            Spacer(minLength: 0)
            if let selectedTree {
                treePanel(selectedTree, side: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { treePanelHeight = $0 }
            } else {
                VStack(spacing: 12) {
                    if !trees.isEmpty {
                        CoachTipView(tips: [.openTree, .rotateForest, .zoomForest])
                        // a cena 3D não é lida pelo VoiceOver: as árvores entram por aqui
                        Color.clear
                            .frame(width: 1, height: 1)
                            .accessibilityElement()
                            .accessibilityLabel("Floresta")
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

    private func treePanel(_ tree: Tree, side: Bool) -> some View {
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
                topBarButton("person.2", label: "Pessoas desta árvore") { panel = .treePeople(tree) }
            }
            if tree.albums.contains(where: { !$0.photos.isEmpty }) {
                if CoachTips.shared.next(of: [.shakeTree]) != nil {
                    shakeHint
                } else {
                    // a dica já sumiu, mas quem usa VoiceOver continua podendo sacudir
                    Button("Sacudir a árvore") { shake() }
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .accessibilityHint("Faz as fotos caírem na grama")
                }
            }
            if !tree.albums.isEmpty {
                if side {
                    // na coluna os cards descem em grade, duas por linha
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10, alignment: .top)],
                                  alignment: .leading, spacing: 10) { albumCards(tree) }
                            .padding(.bottom, 8)
                    }
                    .scrollIndicators(.hidden)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) { albumCards(tree) }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            if side { Spacer(minLength: 0) }
        }
        .padding(.horizontal, side ? 18 : 22)
        .padding(.top, side ? 16 : 10)
        .padding(.bottom, side ? 0 : 16)
        .eloSheetPanel(side ? .trailing : .bottom)
    }

    private func albumCards(_ tree: Tree) -> some View {
        ForEach(tree.albums.sorted { $0.createdAt > $1.createdAt }) { album in
            Button { open(album) } label: { albumCard(album) }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Renomear", systemImage: "pencil") { renameText = album.name; renaming = album }
                    Button("Excluir", systemImage: "trash", role: .destructive) { deletingAlbum = album }
                }
        }
    }

    /// Dica de chacoalhar, dentro do painel; some depois da primeira vez que a pessoa chacoalha.
    private var shakeHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.title3)
                .foregroundStyle(Elo.leaf)
                .accessibilityHidden(true)
            Text("Chacoalhe o celular para as fotos caírem da árvore")
                .font(.subheadline)
                .foregroundStyle(Elo.cream.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        // sem o botão, quem não consegue chacoalhar sacode pela ação de acessibilidade
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Sacudir a árvore") { shake() }
    }

    /// Card da rede: a miniatura com o formato dela, o nome e quantas fotos tem.
    private func albumCard(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AlbumNetworkThumbnail(album: album)
                .frame(width: 112, height: 112)
                .background(.black.opacity(0.35), in: .rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name).font(.headline).lineLimit(1)
                Text(album.photos.count == 1 ? "1 foto" : "\(album.photos.count) fotos")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: 112, alignment: .leading)
        .padding(10)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .combine)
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
        if tree != nil { CoachTips.shared.complete(.openTree) }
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

    /// Prepara os shaders do SceneKit atrás da tela de abertura, sem carregar fotos ou examinar um álbum.
    private func rehearseNetwork() async {
        defer { withAnimation(.easeOut(duration: 0.35)) { warming = false } }
        guard warming, openedAlbum == nil, !standaloneDemo, !couldNotPrepare, let tree = trees.first else { return }
        var still = Transaction()
        still.disablesAnimations = true
        // a cena precisa já ter tamanho para montar a rede
        guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        withTransaction(still) {
            focus.show(FocusData())
            rehearsalTree = tree
        }
        defer {
            withTransaction(still) {
                rehearsalTree = nil
                focus.close()
                if !Task.isCancelled { frameRequest = ForestFrameRequest() }
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func closeAlbum() {
        forestInFocus = false
        albumObscured = false
        albumHub = nil
        focus.close()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { openedAlbum = nil }
    }

    private func shake() {
        CoachTips.shared.complete(.shakeTree)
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
