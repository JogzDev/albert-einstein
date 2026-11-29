import PhotosUI
import SwiftData
import SwiftUI

struct AlbumAddition: View {
    let album: Album
    let searchName: String?
    let startsWithPeople: Bool
    let didChange: (Person?, FusionAlbumActions.ImportResult?) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.name) private var people: [Person]
    @State private var hunt = GalleryHunt.shared
    @State private var mode: Mode
    @State private var showingGallerySearch = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var notice: LocalizedStringKey?
    @State private var discoveries: [AlbumDiscoveries.Discovery] = []
    @State private var postponed: Set<UUID> = []
    @State private var review: AlbumDiscoveries.Discovery?
    @State private var reviewPage = 0
    @State private var lastConfirmed: Person?
    @State private var revision = 0
    @State private var canUndo = false

    private enum Mode: Hashable { case gallery, people }
    private static let reviewPageSize = 8
    private var actions: FusionAlbumActions { .init(context: context, people: people) }

    init(album: Album, searchName: String? = nil, startsWithPeople: Bool = false,
         didChange: @escaping (Person?, FusionAlbumActions.ImportResult?) -> Void) {
        self.album = album
        self.searchName = searchName
        self.startsWithPeople = startsWithPeople
        self.didChange = didChange
        _mode = State(initialValue: startsWithPeople ? .people : .gallery)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    Picker("De onde vêm as fotos?", selection: $mode) {
                        Text("Galeria").tag(Mode.gallery)
                        Text("Por Pessoas").tag(Mode.people)
                    }
                    .pickerStyle(.segmented)
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    if mode == .gallery { gallery }
                    if mode == .people {
                        if album.remainingPhotoSlots > 0, let person = lastConfirmed, !person.isDeleted,
                           !AlbumDiscoveries.photos(of: person, outside: album).isEmpty {
                            NavigationLink("Escolher fotos de \(person.name)", value: person)
                                .buttonStyle(AccentButtonStyle())
                        }
                        reviewList
                        known
                        DisclosureGroup("Busca na fototeca", isExpanded: $showingGallerySearch) {
                            status.padding(.top, 10)
                        }
                        .glassPanel(cornerRadius: 18)
                    }
                }
                .padding(18)
            }
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle(startsWithPeople && mode == .people ? "Revisar rostos" : "Juntar fotos")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
                if let review {
                    ScrollView {
                        suggestion(review).padding(18)
                    }
                    .background { BotanicalPaper().ignoresSafeArea() }
                    .navigationTitle("Revisar rostos")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .navigationDestination(for: Person.self) { person in
                PersonPhotoPicker(person: person, album: album) { photos in
                    do {
                        let available = try PhotoLibrary.albumCandidates(photos.map(\.localIdentifier), in: context)
                        let imported = actions.addPhotos(available, to: album)
                        guard imported.added > 0 else { return false }
                        changed(person, imported: imported)
                        dismiss()
                        return true
                    } catch {
                        return false
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Text(album.photoCountLabel).font(.caption)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if review == nil, canUndo, Undo.manager.canUndo {
                    Button("Desfazer", systemImage: "arrow.uturn.backward") {
                        Undo.manager.undo()
                        context.processPendingChanges()
                        lastConfirmed = nil
                        revision += 1
                        canUndo = false
                    }
                    .buttonStyle(GlassButtonStyle())
                    .padding(.bottom, 6)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: discoveryRevision) {
            let groups: [AlbumDiscoveries.Discovery]
            if showingGallerySearch {
                hunt.refresh(in: context)
                guard let found = try? await AlbumDiscoveries.find(for: album, in: context, people: people) else { return }
                groups = found
            } else {
                groups = await AlbumDiscoveries.inAlbum(album, people: people)
            }
            guard !Task.isCancelled else { return }
            discoveries = AlbumDiscoveries.updating(discoveries, with: groups)
        }
        .onChange(of: picked) {
            if !picked.isEmpty { Task { await bringPicked() } }
        }
        .interactiveDismissDisabled(importing)
        #if DEBUG && targetEnvironment(simulator)
        .task {
            if UserDefaults.standard.bool(forKey: "demoAlbumNaming"),
               UserDefaults.standard.bool(forKey: "demoGalleryDiscoveries") {
                mode = .people
                showingGallerySearch = true
            }
        }
        #endif
    }

    private var discoveryRevision: [Int] {
        [revision, album.photos.reduce(0) { $0 + $1.faces.count },
         showingGallerySearch ? hunt.revision + 1 : 0]
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            if importing {
                ProgressView("Trazendo fotos")
            } else if album.remainingPhotoSlots > 0 {
                galleryPicker
            } else {
                Text("A rede chegou ao limite de \(Album.photoLimit) fotos.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
    }

    @ViewBuilder private var galleryPicker: some View {
        let picker = PhotosPicker(selection: $picked, maxSelectionCount: album.remainingPhotoSlots,
                                  matching: .all(of: [.images, .not(.screenshots)]), photoLibrary: .shared()) {
            Label("Escolher fotos na Galeria", systemImage: "photo.on.rectangle")
        }.buttonStyle(AccentButtonStyle())
        if #available(iOS 27, *), let searchName {
            picker.photosPickerSearchText(PHPickerSearchText(searchName))
        } else {
            picker
            if let searchName {
                Text("Busque por \(searchName) no seletor de fotos.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hunt.analyzed > 0 {
                Text("\(hunt.analyzed) fotos analisadas").font(.headline)
            }
            if hunt.isRunning {
                if hunt.total > 0 {
                    ProgressView(value: Double(hunt.checked), total: Double(hunt.total)) {
                        Text("Verificando \(hunt.checked) de \(hunt.total) fotos")
                    }.tint(BotanicalStyle.accent)
                } else {
                    ProgressView("Preparando a busca")
                }
                Button("Pausar busca") { hunt.stop() }.buttonStyle(GlassButtonStyle())
            } else {
                Button(searchTitle, systemImage: "person.crop.rectangle") {
                    Task { await hunt.start(in: context) }
                }
                .buttonStyle(AccentButtonStyle())
                if hunt.needsAccess {
                    Text("Permita o acesso às fotos em Ajustes.").font(.footnote).foregroundStyle(.secondary)
                } else if hunt.interrupted {
                    Text("O iOS interrompeu a busca. Continue no app do ponto em que parou.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if hunt.failed {
                    Text("A busca pausou. Você pode retomar de onde parou.").font(.footnote).foregroundStyle(.secondary)
                } else if hunt.waiting > 0 {
                    Text("\(hunt.waiting) fotos aguardando análise").font(.footnote).foregroundStyle(.secondary)
                } else if hunt.finishedLibrary {
                    Text("Busca em dia nas fotos acessíveis").font(.footnote).foregroundStyle(.secondary)
                } else if hunt.total > 0, hunt.checked == hunt.total {
                    Text("Lote concluído").font(.footnote).foregroundStyle(.secondary)
                } else if !hunt.enabled, hunt.total == 0 {
                    Text("A análise acontece no iPhone. Você escolhe quais fotos entram na rede.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
    }

    private var searchTitle: LocalizedStringKey {
        if hunt.finishedLibrary { return "Buscar novas fotos" }
        if hunt.enabled || hunt.total > 0 || hunt.interrupted { return "Continuar busca" }
        return "Procurar na Galeria"
    }

    private var reviewList: some View {
        let pending = discoveries.filter { !$0.pendingFaces.isEmpty && (showingGallerySearch || !$0.outsideAlbum) }
        let visible = pending.filter { !postponed.contains($0.id) }
        let delayed = pending.count - visible.count
        let suggested = Set(pending.flatMap(\.pendingFaces).map(\.id))
        let individual = album.orderedPhotos.flatMap { photo in
            photo.faces.filter { !$0.isDeleted && $0.person == nil && !suggested.contains($0.id) }
                .sorted { ($0.x, $0.y, $0.id.uuidString) < ($1.x, $1.y, $1.id.uuidString) }
        }
        return LazyVStack(alignment: .leading, spacing: 10) {
            if !visible.isEmpty {
                Text("Rostos para revisar").font(.title(.headline)).accessibilityAddTraits(.isHeader)
                ForEach(visible) { item in
                    Button {
                        openReview(item)
                    } label: {
                        HStack(spacing: 10) {
                            if let face = item.pendingFaces.first {
                                FaceThumbnail(face: face, side: 44)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                if let person = item.card.person {
                                    Text(person.isOwner ? "É você?" : "É \(person.name)?").font(.headline)
                                } else {
                                    Text("Quem é?").font(.headline)
                                }
                                Text("\(item.pendingFaces.count) rostos")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                        }
                        .glassPanel(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                }
            }
            if !individual.isEmpty {
                Text("Rostos sem nome").font(.title(.headline)).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(Array(individual.enumerated()), id: \.element.id) { index, face in
                        Button {
                            let card = FaceAsk(id: face.id.uuidString, person: nil, faces: [face])
                            openReview(.init(card: card, connections: [], outsideAlbum: false))
                        } label: {
                            FaceThumbnail(face: face, side: 56)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Nomear rosto \(index + 1)")
                        .accessibilityIdentifier("albumUnnamedFace")
                    }
                }
            }
            if delayed > 0 {
                Button("Rever sugestões adiadas (\(delayed))") { postponed.removeAll() }
                    .buttonStyle(GlassButtonStyle())
            }
        }
    }

    private func openReview(_ item: AlbumDiscoveries.Discovery) {
        let snapshot = item.pendingFaces
        guard !snapshot.isEmpty else { return }
        reviewPage = 0
        review = item.displaying(snapshot, id: item.id)
    }

    private func suggestion(_ discovery: AlbumDiscoveries.Discovery) -> some View {
        let card = discovery.card
        let peopleActions = PeopleActions(context: context, people: people)
        // The draft keeps its page and original face membership while analysis updates the list.
        let pending = card.faces
        let lastPage = max(0, (pending.count - 1) / Self.reviewPageSize)
        let page = min(reviewPage, lastPage)
        let eligible = Array(pending.dropFirst(page * Self.reviewPageSize).prefix(Self.reviewPageSize))
        return VStack(alignment: .leading, spacing: 8) {
            if discovery.outsideAlbum {
                Text("Encontrado na Galeria").font(.footnote).foregroundStyle(.secondary)
            }
            if lastPage > 0 {
                HStack {
                    Button("Rostos anteriores", systemImage: "chevron.left") { reviewPage = page - 1 }
                        .disabled(page == 0)
                    Text("\(page + 1) de \(lastPage + 1)")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Próximos rostos", systemImage: "chevron.right") { reviewPage = page + 1 }
                        .disabled(page == lastPage)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(GlassButtonStyle())
            }
            ForEach(discovery.connections.prefix(2)) { connection in
                if connection.person.isOwner {
                    Text("\(connection.count) fotos com você").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("\(connection.count) fotos com \(connection.person.name)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            FaceSuggestionCard(
                faces: eligible,
                person: card.person,
                confirm: { faces, person in
                    let faces = faces.filter { !$0.isDeleted && $0.person == nil }
                    guard !faces.isEmpty, !person.isDeleted else { return }
                    peopleActions.assign(faces, to: person)
                    review = nil
                    changed(person)
                },
                save: { faces, name in
                    if let person = peopleActions.name(faces.filter { !$0.isDeleted && $0.person == nil }, as: name) {
                        review = nil
                        changed(person)
                    }
                },
                makeOwner: people.contains(where: \.isOwner) ? nil : { faces, name in
                    if let person = peopleActions.name(faces.filter { !$0.isDeleted && $0.person == nil }, as: name, owner: true) {
                        review = nil
                        changed(person)
                    }
                },
                postpone: {
                    postponed.insert(discovery.id)
                    review = nil
                },
                showsFaceGrid: true,
                existingPeople: people.filter { !$0.isDeleted }
            )
            .id(page)
        }
    }

    private var known: some View {
        let nearby = AlbumDiscoveries.nearbyPeople(album)
        let ordered = people.sorted { a, b in
            let first = a.isOwner || nearby.contains(a.id)
            let second = b.isOwner || nearby.contains(b.id)
            if first != second { return first }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let entries = (album.remainingPhotoSlots > 0 ? ordered : [])
            .map { (person: $0, photos: AlbumDiscoveries.photos(of: $0, outside: album)) }
            .filter { !$0.photos.isEmpty }
        return VStack(alignment: .leading, spacing: 10) {
            if !entries.isEmpty {
                Text("Fotos por pessoa").font(.title(.headline))
                ForEach(entries, id: \.person.id) { entry in
                    NavigationLink(value: entry.person) {
                        HStack {
                            if entry.person.isOwner { Text("Eu") } else { Text(entry.person.name) }
                            Spacer()
                            Text("\(entry.photos.count) fotos").font(.footnote).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .frame(minHeight: 36)
                        .glassPanel(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func changed(_ person: Person?, imported: FusionAlbumActions.ImportResult? = nil) {
        canUndo = true
        lastConfirmed = person
        revision += 1
        if showingGallerySearch { hunt.refresh(in: context) }
        didChange(person, imported)
    }

    private func bringPicked() async {
        guard !importing else { return }
        importing = true
        defer { picked = []; importing = false }
        notice = nil
        guard await PhotoLibrary.requestAccess() else {
            notice = "Permita o acesso às fotos em Ajustes."
            return
        }
        do {
            let photos = try actions.pickedPhotos(picked.compactMap(\.itemIdentifier))
            let imported = actions.addPhotos(photos, to: album)
            if imported.added > 0 {
                changed(nil, imported: imported)
                dismiss()
            } else if imported.overflow > 0 {
                notice = "A rede chegou ao limite de \(Album.photoLimit) fotos."
            } else {
                notice = "Nenhuma foto nova entrou na rede."
            }
        } catch {
            notice = "Não foi possível trazer as fotos."
        }
    }
}

private struct PersonPhotoPicker: View {
    let person: Person
    let album: Album
    let bring: ([Photo]) -> Bool
    @State private var selected: Set<String> = []
    @State private var couldNotBring = false

    var body: some View {
        let photos = AlbumDiscoveries.photos(of: person, outside: album)
        let remaining = album.remainingPhotoSlots
        let bringTitle: LocalizedStringKey = selected.isEmpty ? "Trazer fotos" : "Trazer \(selected.count) fotos"
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(photos) { photo in
                    let isSelected = selected.contains(photo.localIdentifier)
                    Button {
                        if isSelected { selected.remove(photo.localIdentifier) }
                        else if selected.count < remaining { selected.insert(photo.localIdentifier) }
                    } label: {
                        AssetThumbnail(localIdentifier: photo.localIdentifier, specimen: true)
                            .clipShape(.rect(cornerRadius: 10))
                            .overlay(alignment: .topTrailing) {
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(BotanicalStyle.accent)
                                        .padding(8)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(PhotoCaption.label(photo.date))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .disabled(!isSelected && selected.count >= remaining)
                }
            }
            .padding(18)
        }
        .background { BotanicalPaper().ignoresSafeArea() }
        .navigationTitle(person.isOwner ? String(localized: "Eu") : person.name)
        .alert("Não foi possível trazer as fotos.", isPresented: $couldNotBring) { Button("OK") {} }
        .safeAreaInset(edge: .bottom) {
            Button(bringTitle) {
                couldNotBring = !bring(photos.filter { selected.contains($0.localIdentifier) })
            }
            .buttonStyle(AccentButtonStyle())
            .disabled(selected.isEmpty || remaining == 0)
            .padding(.bottom, 12)
        }
    }
}
