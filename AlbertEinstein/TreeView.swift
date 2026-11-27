import PhotosUI
import RedeKit
import SwiftData
import SwiftUI

struct TreeView: View {
    let tree: Tree
    let artwork: BotanicalTreeArchive
    @Environment(\.modelContext) private var context
    @Query private var people: [Person]
    @Query private var faces: [Face]
    @Query private var trees: [Tree]
    @State private var picked: [PhotosPickerItem] = []
    @State private var toMove: [Photo] = []
    @State private var notice: String?
    @State private var layout: RootLayout?
    @State private var showingPlant = false
    @State private var selected: String?
    @State private var opened: TreeMoment?
    @State private var initialPhotoIndex: Int?
    @Namespace private var momentTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingPeople = false
    @State private var suggestions: [FaceSuggestion] = []
    @State private var asksEnabled = false
    @State private var didPrepareAsks = false
    @State private var postponed = false
    @State private var namingCooldown = false
    @State private var isGrowing = false
    #if DEBUG
    @State private var didDemoOpen = false
    @State private var didShowDemoPeople = false
    #endif

    var body: some View {
        treeScreen
        .navigationTitle(tree.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(tree.name)
                    .font(.title(.headline))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showingPeople = true } label: {
                    Image(systemName: "person.2").frame(minWidth: 20, minHeight: 44)
                }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel("Pessoas")
                Menu {
                    Button("Ver todas as fotos") { openAllPhotos() }
                } label: { Image(systemName: "ellipsis").frame(minHeight: 44) }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel("Fotos da árvore")
                PhotosPicker(selection: $picked, matching: .all(of: [.images, .not(.screenshots)]), photoLibrary: .shared()) {
                    Image(systemName: "plus").frame(minWidth: 20, minHeight: 44)
                }
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel("Trazer fotos")
            }
        }
        .sheet(isPresented: $showingPeople) {
            PeopleSection(tree: tree)
                .presentationBackground(BotanicalStyle.sheet)
        }
        .sheet(isPresented: $showingPlant) {
            PlantPeopleSheet(tree: tree)
        }
        .fullScreenCover(item: $opened) { moment in
            let dates = Dictionary(uniqueKeysWithValues: tree.photos.compactMap { photo in
                photo.date.map { (photo.localIdentifier, $0) }
            })
            let momentPeople = Set(tree.photos.filter { moment.photoIDs.contains($0.localIdentifier) }
                .flatMap { $0.faces.compactMap { $0.person?.name } }).sorted()
            PhotoPresentation(sourceID: moment.id, namespace: momentTransition) { close in
                MomentView(
                    moment: moment, dates: dates, people: momentPeople,
                    initialPhotoIndex: initialPhotoIndex, close: close
                )
            }
        }
        .onChange(of: picked) {
            Task { await importPicked() }
        }
        .alert(
            "Fotos em outra árvore",
            isPresented: Binding(get: { !toMove.isEmpty }, set: { if !$0 { toMove = [] } })
        ) {
            Button("Mover para \(tree.name)") { toMove.forEach { $0.tree = tree } }
            Button("Deixar onde estão", role: .cancel) {}
        } message: {
            if toMove.count == 1, let other = toMove.first?.tree {
                Text("Esta foto já está na árvore \(other.name). Cada foto mora em uma árvore só.")
            } else {
                Text("\(toMove.count) fotos já estão em outras árvores. Cada foto mora em uma árvore só.")
            }
        }
        .alert(
            "Não deu para trazer tudo",
            isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }),
            presenting: notice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice)
        }
    }

    private var treeScreen: some View {
        let input = rootInput
        return networkContent
        .overlay(alignment: .bottom) { namingCard }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: nextAsk?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: namingCooldown)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isGrowing)
        .background { BotanicalPaper().ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .tint(BotanicalStyle.accent)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .toolbarBackground(BotanicalStyle.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // RN11: the layout is computed only when moments or people change, off the main thread.
        .task(id: input) {
            let updated = await Self.layout(input, previousLanes: layout?.lanes ?? [:])
            guard !Task.isCancelled else { return }
            layout = updated
            #if DEBUG
            if let name = UserDefaults.standard.string(forKey: "demoSelect") {
                selected = people.first { $0.name == name }?.id.uuidString
            }
            if UserDefaults.standard.bool(forKey: "demoPeople"), !didShowDemoPeople {
                didShowDemoPeople = true
                showingPeople = true
            }
            initialPhotoIndex = UserDefaults.standard.string(forKey: "demoPhoto").flatMap(Int.init)
            if !didDemoOpen, let value = UserDefaults.standard.string(forKey: "demoOpen"),
               let index = Int(value), updated.nodes.indices.contains(index) {
                // Wait for the crown and the prepared roots to be on screen.
                try? await Task.sleep(for: .milliseconds(1600))
                guard !Task.isCancelled else { return }
                didDemoOpen = true
                let node = updated.nodes[index]
                openMoment(TreeMoment(id: node.id, date: node.date, photoIDs: node.photoIDs, personIDs: node.personIDs))
            }
            #endif
        }
        .task {
            guard !didPrepareAsks else { return }
            didPrepareAsks = true
            postponed = false
            asksEnabled = true
        }
        .task(id: namingCooldown) {
            guard namingCooldown else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            namingCooldown = false
        }
        .task(id: suggestionRevision) {
            let updated = await FaceIndex.suggestions(faces: faces, trees: trees)
            guard !Task.isCancelled else { return }
            suggestions = updated
        }
    }

    private var networkContent: some View {
        let moments = treeMoments
        let names = Dictionary(uniqueKeysWithValues: people.map { ($0.id.uuidString, $0.name) })
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                if let layout { PeopleChips(layout: layout, names: names, selected: $selected) }
                Button { showingPlant = true } label: {
                    Label("Plantar", systemImage: "leaf")
                        .font(.subheadline.weight(.bold)).frame(minHeight: 44)
                }
                .buttonStyle(GlassButtonStyle())
                .padding(.trailing, 12)
            }
            if let layout {
                RootTreeViewport(tree: tree, artwork: artwork, layout: layout, names: names,
                                 selected: $selected, momentTransition: momentTransition, open: openMoment,
                                 isObscured: showingPeople || showingPlant || opened != nil,
                                 growthChanged: { isGrowing = $0 }, momentCount: moments.count)
            } else { Spacer() }
        }
    }

    private var visibleAsk: FaceAsk? {
        guard !showingPeople, !showingPlant, opened == nil, !isGrowing, !namingCooldown else { return nil }
        return nextAsk
    }

    @ViewBuilder
    private var namingCard: some View {
        if let ask = visibleAsk {
            FaceSuggestionCard(
                faces: ask.faces, person: ask.person,
                confirm: confirmFaces, save: { saveName($0, as: $1) },
                makeOwner: ownerAction,
                postpone: { postponed = true }
            )
            .id(ask.id)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var ownerAction: (([Face], String) -> Void)? {
        guard !people.contains(where: \.isOwner) else { return nil }
        return { saveName($0, as: $1, owner: true) }
    }

    private var suggestionRevision: String {
        faces.map { "\($0.id)-\($0.person?.id.uuidString ?? "")-\(String(describing: $0.photo?.tree?.persistentModelID))" }
            .sorted().joined(separator: "/")
    }

    private var nextAsk: FaceAsk? {
        guard asksEnabled, !postponed else { return nil }
        let ordered = suggestions.filter { $0.personID != nil } + suggestions.filter { $0.personID == nil }
        return FaceAsk.make(suggestions: ordered, faces: faces, people: people, tree: tree).first
    }

    private func confirmFaces(_ faces: [Face], to person: Person) {
        namingCooldown = true
        PeopleActions(context: context, people: people).assign(faces, to: person)
    }

    private func saveName(_ faces: [Face], as value: String, owner: Bool = false) {
        namingCooldown = true
        PeopleActions(context: context, people: people).name(faces, as: value, owner: owner)
    }

    private func openMoment(_ moment: TreeMoment) {
        var transaction = Transaction()
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) { opened = moment }
    }

    /// Time = depth: newest moment on top, undated photos last, each its own moment (RN04).
    private var treeMoments: [TreeMoment] {
        let (dated, undated) = tree.moments
        let peopleByPhoto = Dictionary(uniqueKeysWithValues: tree.photos.map { photo in
            (photo.localIdentifier, Set(photo.faces.compactMap { $0.person }.map(\.id.uuidString)))
        })
        func people(in ids: [String]) -> Set<String> {
            ids.reduce(into: Set<String>()) { $0.formUnion(peopleByPhoto[$1] ?? []) }
        }
        return dated.reversed().map { TreeMoment(id: $0.id, date: $0.start, photoIDs: $0.photoIDs, personIDs: people(in: $0.photoIDs)) }
            + undated.map { TreeMoment(id: $0, date: nil, photoIDs: [$0], personIDs: people(in: [$0])) }
    }

    private struct RootInput: Hashable, Sendable {
        let moments: [RootMoment]
        let planted: [String]
        let owner: String?
    }

    private var rootInput: RootInput {
        let photos = Dictionary(uniqueKeysWithValues: tree.photos.map { photo in
            (photo.localIdentifier, RootPhoto(id: photo.localIdentifier, date: photo.date,
                                              personIDs: Set(photo.faces.compactMap { $0.person?.id.uuidString })))
        })
        let valid = Set(people.map { $0.id.uuidString })
        return RootInput(moments: treeMoments.map {
            RootMoment(id: $0.id, date: $0.date, photos: $0.photoIDs.compactMap { photos[$0] })
        }, planted: tree.plantedPersonIDs.filter { valid.contains($0) }, owner: people.first(where: \.isOwner)?.id.uuidString)
    }

    @concurrent
    nonisolated private static func layout(_ input: RootInput, previousLanes: [String: Double]) async -> RootLayout {
        RootLayout(moments: input.moments, plantedIDs: input.planted, ownerID: input.owner, previousLanes: previousLanes)
    }

    private func openAllPhotos() {
        openMoment(TreeMoment(id: "all-photos", date: nil,
                              photoIDs: treeMoments.flatMap(\.photoIDs), personIDs: []))
    }

    private func importPicked() async {
        let ids = picked.compactMap(\.itemIdentifier)
        picked = []
        guard !ids.isEmpty else { return }
        guard await PhotoLibrary.requestAccess() else {
            notice = "O app precisa de acesso às fotos. Libere em Ajustes › Privacidade › Fotos."
            return
        }
        do {
            let result = try PhotoLibrary.importPhotos(ids, into: tree, context: context)
            toMove = result.inOtherTrees
            await FaceIndex.analyzePending(in: context)
            postponed = false
            asksEnabled = true
            suggestions = await FaceIndex.suggestions(faces: faces, trees: trees)
            if result.unreadable > 0 {
                notice = "\(result.unreadable) fotos não puderam ser lidas. Permita acesso a todas as fotos em Ajustes."
            }
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// Named people in this tree. Tapping one lights up their thread and dims the rest.
private struct PeopleChips: View {
    let layout: RootLayout
    let names: [String: String]
    @Binding var selected: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(layout.roots.map(\.id), id: \.self) { id in
                        let isOn = selected == id
                        let color = BotanicalStyle.accent
                        Button {
                            selected = isOn ? nil : id
                        } label: {
                            Text(names[id] ?? "?")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isOn ? color : .white.opacity(0.85))
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: 20, minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(GlassButtonStyle())
                        .overlay(Capsule().strokeBorder(isOn ? color : .white.opacity(0.12), lineWidth: 1))
                        .id(id)
                        .opacity(selected == nil || isOn ? 1 : 0.65)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 5)
            }
            .scrollIndicators(.hidden)
            .overlay(alignment: .bottom) {
                Rectangle().fill(BotanicalStyle.ink.opacity(0.12)).frame(height: 0.5)
                    .padding(.horizontal, 24)
            }
            .transaction { if reduceMotion { $0.disablesAnimations = true } }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selected)
            .onChange(of: selected) {
                if let selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }

}

/// Stays a placeholder when the asset is gone or unavailable (RN01).
struct AssetThumbnail: View {
    let localIdentifier: String
    var specimen = false
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(specimen ? BotanicalStyle.paperShade : Color(uiColor: .quaternarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if specimen {
                    Image(systemName: "photo")
                        .font(.system(size: 12, weight: .ultraLight))
                        .foregroundStyle(BotanicalStyle.ink.opacity(0.45))
                }
            }
            .clipped()
            .accessibilityLabel("Foto")
            .task(id: localIdentifier) {
                image = await PhotoLibrary.thumbnail(for: localIdentifier, side: 80 * displayScale)
            }
    }
}
