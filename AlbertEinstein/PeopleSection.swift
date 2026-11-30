import Photos
import RedeKit
import SwiftData
import SwiftUI

/// A botanical register of the people in one tree (RN06, RN07).
struct PeopleSection: View {
    let tree: Tree
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.modelContext) private var context
    @Query private var faces: [Face]
    @Query private var trees: [Tree]
    @Query(sort: \Person.name) private var people: [Person]
    @State private var suggestions: [FaceSuggestion] = []
    @State private var personToDelete: Person?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        closeButton.frame(maxWidth: .infinity, alignment: .trailing)
                        sheetTitle
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        sheetTitle
                        Spacer(minLength: 16)
                        closeButton
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if faces.contains(where: { $0.photo?.tree == tree }) {
                        if asks.isEmpty && namedPeople.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Ainda sem sugestões")
                                    .font(.title(.title2))
                                Text("Os rostos são sugeridos em 5 fotos de momentos diferentes ou em 8 fotos de um mesmo momento.")
                                    .font(.body)
                                    .foregroundStyle(BotanicalStyle.graphite)
                            }
                            .padding(.vertical, 32)
                        }
                        ForEach(asks) { ask in
                            FaceSuggestionCard(
                                faces: ask.faces, person: ask.person,
                                confirm: assign, save: name
                            )
                        }
                        if !namedPeople.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(namedPeople) { person in
                                    VStack(alignment: .leading, spacing: 0) {
                                        NamedPersonRow(
                                            person: person,
                                            faceCount: person.faces.count { $0.photo?.tree == tree },
                                            rename: { actions.rename(person, to: $0) },
                                            delete: { personToDelete = person }
                                        )
                                        if person.isOwner {
                                            Text("Sua raiz central").font(.caption).foregroundStyle(BotanicalStyle.accent)
                                        } else if tree.plantedPersonIDs.contains(person.id.uuidString) {
                                            Button("Tirar raiz desta árvore") { actions.uproot(person, from: tree) }
                                                .buttonStyle(GlassButtonStyle())
                                        } else {
                                            Button("Plantar") { actions.plant(person, in: tree) }
                                                .buttonStyle(AccentButtonStyle())
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Nenhum rosto ainda")
                                .font(.title(.title2))
                            Text("Os rostos aparecem aqui depois que as fotos são analisadas, no aparelho.")
                                .font(.body)
                                .foregroundStyle(BotanicalStyle.graphite)
                        }
                        .padding(.vertical, 32)
                    }
                    if !people.isEmpty {
                        ownerChoice
                    }
                }
                .frame(maxWidth: 600, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background { BotanicalPaper().ignoresSafeArea() }
        .foregroundStyle(BotanicalStyle.ink)
        .tint(BotanicalStyle.accent)
        .presentationBackground(BotanicalStyle.sheet)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .preferredColorScheme(.dark)
        // Recompute when faces arrive or get a person, just as before the sheet redesign.
        .task(id: "\(faces.count)-\(people.count)-\(faces.count { $0.person != nil })") {
            let updated = await FaceIndex.suggestions(faces: faces, trees: trees)
            guard !Task.isCancelled else { return }
            suggestions = updated
        }
        .confirmationDialog(
            personToDelete.map { Text("Apagar \($0.name)?") } ?? Text("Apagar pessoa?"),
            isPresented: Binding(
                get: { personToDelete != nil },
                set: { if !$0 { personToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: personToDelete
        ) { person in
            Button("Apagar pessoa", role: .destructive) { delete(person) }
            Button("Cancelar", role: .cancel) {}
        } message: { person in
            Text("Os rostos de \(person.name) ficam sem nome em todas as árvores e podem ser sugeridos de novo.")
        }
    }

    private var sheetTitle: some View {
        Text("Pessoas")
            .font(.title(.largeTitle))
            .accessibilityAddTraits(.isHeader)
    }

    private var closeButton: some View {
        Button("OK") { dismiss() }
            .buttonStyle(GlassButtonStyle())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var namedPeople: [Person] {
        people.filter { person in person.faces.contains { $0.photo?.tree == tree } }
    }

    private var ownerChoice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Você é")
                .font(.title(.title3))
                .accessibilityAddTraits(.isHeader)
            Menu {
                Picker("Você é", selection: Binding(
                    get: { people.first(where: \.isOwner)?.id },
                    set: { id in
                        actions.setOwner(id)
                    }
                )) {
                    Text("Ninguém aqui").tag(UUID?.none)
                    ForEach(people) { Text($0.name).tag(Optional($0.id)) }
                }
            } label: {
                HStack(spacing: 16) {
                    Text(people.first(where: \.isOwner)?.name ?? String(localized: "Ninguém aqui"))
                        .font(.body)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityLabel("Você é")
            .accessibilityValue(Text(people.first(where: \.isOwner)?.name ?? String(localized: "Ninguém aqui")))
            Text("Sua raiz fica no centro e passa pelas fotos em que você aparece.")
                .font(.subheadline)
                .foregroundStyle(BotanicalStyle.graphite)
        }
        .padding(.top, 16)
        .overlay(alignment: .top) {
            Rectangle().fill(BotanicalStyle.ink.opacity(0.2)).frame(height: 0.5)
        }
    }

    private var actions: PeopleActions { PeopleActions(context: context, people: people) }

    private func assign(_ faces: [Face], to person: Person) {
        actions.assign(faces, to: person)
    }

    private func name(_ faces: [Face], as value: String) {
        actions.name(faces, as: value)
    }

    private func delete(_ person: Person) {
        context.undoManager?.beginUndoGrouping()
        // Release faces explicitly so the suggestions can refresh immediately.
        for face in person.faces { face.person = nil }
        for tree in trees { tree.plantedPersonIDs.removeAll { $0 == person.id.uuidString } }
        context.delete(person)
        context.undoManager?.endUndoGrouping()
        personToDelete = nil
    }

    private var asks: [FaceAsk] {
        FaceAsk.make(suggestions: suggestions, faces: faces, people: people, tree: tree)
    }
}

struct FaceSuggestionCard: View {
    let faces: [Face]
    let person: Person?
    let confirm: ([Face], Person) -> Void
    let save: ([Face], String) -> Void
    var makeOwner: (([Face], String) -> Void)? = nil
    var postpone: (() -> Void)? = nil
    var showsFaceGrid = false
    var existingPeople: [Person] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosingOwner = false
    @State private var excludedIDs: Set<UUID> = []
    @State private var name = ""
    // A rejection lets the user name this group themselves. It lasts for this card's lifetime.
    @State private var rejectedMatch = false
    /// Nome já mapeado tocado nas sugestões, esperando a confirmação.
    @State private var knownMatch: Person?
    @FocusState private var nameFocused: Bool

    private var includedFaces: [Face] { faces.filter { !excludedIDs.contains($0.id) } }
    private var canSave: Bool {
        !includedFaces.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let person, !rejectedMatch {
                    Text(person.isOwner ? "É você?" : "É \(person.name)?")
                } else {
                    Text(choosingOwner ? "Como você se chama?" : "Quem é?")
                }
            }
            .font(.title(.title2))
            .accessibilityAddTraits(.isHeader)

            if showsFaceGrid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 76), spacing: 12)], spacing: 12) {
                    thumbnails
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) { thumbnails }
                        .padding(.vertical, 2)
                }
            }
            Text("Toque num rosto para incluí-lo ou deixá-lo de fora.")
                .font(.caption)
                .foregroundStyle(BotanicalStyle.graphite)

            if let person, !rejectedMatch {
                HStack(spacing: 16) {
                    Button("Sim") { confirm(includedFaces, person) }
                        .buttonStyle(AccentButtonStyle())
                        .disabled(includedFaces.isEmpty)
                    Button("Não") { rejectedMatch = true }
                        .buttonStyle(GlassButtonStyle())
                        .frame(minWidth: 44, minHeight: 44)
                    if let postpone {
                        Button("Agora não", action: postpone)
                            .buttonStyle(GlassButtonStyle())
                            .frame(minHeight: 44)
                    }
                }
            } else {
                TextField("Nome", text: $name, prompt: Text("Nome").foregroundStyle(BotanicalStyle.graphite))
                    .font(.title3)
                    .foregroundStyle(.white)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .onSubmit { saveName() }
                    .frame(minHeight: 44)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(BotanicalStyle.graphite.opacity(0.5)).frame(height: 0.5)
                    }
                    .accessibilityLabel("Nome da pessoa")
                if !choosingOwner {
                    KnownNameSuggestions(query: name, people: existingPeople) { known in
                        nameFocused = false
                        knownMatch = known
                    }
                    .disabled(includedFaces.isEmpty)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { namingActions }
                    VStack(alignment: .leading, spacing: 8) { namingActions }
                }
                if !choosingOwner, !existingPeople.isEmpty {
                    Menu {
                        ForEach(existingPeople) { known in
                            Button(known.name) {
                                nameFocused = false
                                confirm(includedFaces, known)
                            }
                        }
                    } label: {
                        Label("Usar nome salvo", systemImage: "person.crop.circle.badge.checkmark")
                            .frame(minHeight: 44)
                    }
                    .disabled(includedFaces.isEmpty)
                    .tint(BotanicalStyle.accent)
                }
            }
        }
        .glassPanel()
        .foregroundStyle(.white)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .knownPersonConfirmation($knownMatch, faceCount: includedFaces.count) { known in
            confirm(includedFaces, known)
            name = ""
        }
    }

    private var thumbnails: some View {
        ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
            let included = !excludedIDs.contains(face.id)
            Button {
                if included { excludedIDs.insert(face.id) } else { excludedIDs.remove(face.id) }
            } label: {
                FaceThumbnail(face: face)
                    .opacity(included ? 1 : 0.3)
                    .overlay {
                        if !included {
                            Path { path in
                                path.move(to: CGPoint(x: 10, y: 54))
                                path.addLine(to: CGPoint(x: 54, y: 10))
                            }
                            .stroke(BotanicalStyle.ink, lineWidth: 0.75)
                        }
                    }
                    .frame(width: 64, height: 64)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                included
                    ? Text("Rosto \(index + 1) de \(faces.count), incluído")
                    : Text("Rosto \(index + 1) de \(faces.count), deixado de fora")
            )
            .accessibilityHint(included ? Text("Toque para deixar de fora.") : Text("Toque para incluir."))
            .accessibilityAddTraits(included ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var namingActions: some View {
        Button("Guardar", action: saveName)
            .buttonStyle(AccentButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .disabled(!canSave)
        if let makeOwner, !choosingOwner {
            Button("Sou eu") {
                if canSave {
                    nameFocused = false
                    makeOwner(includedFaces, name)
                } else {
                    choosingOwner = true
                    nameFocused = true
                }
            }
            .buttonStyle(GlassButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .disabled(includedFaces.isEmpty)
            .frame(minHeight: 44)
        }
        if let postpone {
            Button("Agora não") {
                nameFocused = false
                postpone()
            }
            .buttonStyle(GlassButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 44)
        }
    }

    private func saveName() {
        guard canSave else { return }
        nameFocused = false
        if choosingOwner, let makeOwner {
            makeOwner(includedFaces, name)
        } else {
            save(includedFaces, name)
        }
        name = ""
    }
}

private struct NamedPersonRow: View {
    let person: Person
    let faceCount: Int
    let rename: (String) -> Void
    let delete: () -> Void
    @State private var editing = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if editing {
                TextField("Nome", text: $name, prompt: Text("Nome").foregroundStyle(BotanicalStyle.graphite))
                    .font(.title2)
                    .foregroundStyle(.white)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($nameFocused)
                    .onSubmit { saveName() }
                    .frame(minHeight: 44)
                    .accessibilityLabel("Nome da pessoa")
                HStack(spacing: 16) {
                    Button("Guardar", action: saveName)
                        .buttonStyle(AccentButtonStyle())
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancelar") { editing = false }
                        .buttonStyle(GlassButtonStyle())
                        .frame(minWidth: 44, minHeight: 44)
                }
            } else {
                Text(person.name)
                    .font(.title(.title2))
            }
            Group {
                if faceCount == 1 {
                    Text("1 rosto nesta árvore")
                } else {
                    Text("\(faceCount) rostos nesta árvore")
                }
            }
            .font(.subheadline)
            .foregroundStyle(BotanicalStyle.graphite)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 20)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(BotanicalStyle.ink.opacity(0.2)).frame(height: 0.5)
        }
        .contextMenu {
            Button("Renomear", systemImage: "pencil", action: beginRenaming)
            Button("Apagar", systemImage: "trash", role: .destructive, action: delete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("Renomear"), beginRenaming)
        .accessibilityAction(named: Text("Apagar"), delete)
    }

    private func beginRenaming() {
        name = person.name
        editing = true
        nameFocused = true
    }

    private func saveName() {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        nameFocused = false
        editing = false
        rename(value)
    }
}

struct PersonRenameSheet: View {
    let person: Person
    var didRename: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var people: [Person]
    @State private var name: String
    @FocusState private var typing: Bool

    init(person: Person, didRename: @escaping () -> Void = {}) {
        self.person = person
        self.didRename = didRename
        _name = State(initialValue: person.name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var inUse: Bool {
        people.contains { $0.id != person.id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nome", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($typing)
                    .accessibilityIdentifier("personRenameField")
                if inUse { Text("Este nome já está em uso.").foregroundStyle(.secondary) }
            }
            .scrollContentBackground(.hidden)
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle("Renomear pessoa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let actions = PeopleActions(context: context, people: people)
                        if actions.rename(person, to: trimmed, allowMerge: false) {
                            didRename()
                            dismiss()
                        }
                    }
                    .disabled(trimmed.isEmpty || trimmed == person.name || inUse)
                }
            }
        }
        .task { typing = true }
        .presentationDetents([.medium])
    }
}

struct FaceThumbnail: View {
    let face: Face
    var side: CGFloat = 64
    @State private var image: UIImage?

    var body: some View {
        Circle()
            .fill(BotanicalStyle.paperShade)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: side * 0.4375, weight: .ultraLight))
                        .foregroundStyle(BotanicalStyle.graphite)
                }
            }
            .frame(width: side, height: side)
            .clipShape(.circle)
            .overlay(Circle().strokeBorder(BotanicalStyle.glow.opacity(0.8), lineWidth: 0.8))
            .accessibilityHidden(true)
            .task(id: face.id) {
                #if DEBUG
                if face.photo?.localIdentifier.hasPrefix("synthetic-") == true { return }
                #endif
                let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                guard access == .authorized || access == .limited,
                      let id = face.photo?.localIdentifier else { return }
                image = await PhotoLibrary.faceCrop(for: id, box: face.box)
            }
    }
}

#if DEBUG
#Preview("Pessoas · registro e sugestões") {
    let container = try! ModelContainer(
        for: Tree.self, Person.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    let tree = Tree(name: "Família")
    let person = Person(name: "Ana")
    container.mainContext.insert(tree)
    container.mainContext.insert(person)
    // Distinct moments and embeddings exercise RN07 while unavailable assets show placeholders.
    for index in 0..<5 {
        let photo = Photo(
            localIdentifier: "people-preview-\(index)",
            date: Date(timeIntervalSinceReferenceDate: 800_000_000 - Double(index) * 172_800),
            latitude: nil, longitude: nil, tree: tree
        )
        photo.analysisVersion = FaceAnalyzer.analysisVersion
        container.mainContext.insert(photo)
        let face = Face(
            box: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4),
            embedding: index < 2 ? [1, 0] : [0, 1], photo: photo
        )
        container.mainContext.insert(face)
        if index == 0 { face.person = person }
    }
    return PeopleSection(tree: tree).modelContainer(container)
}
#endif

/// Ao digitar um nome: as pessoas já nomeadas que combinam com o que foi escrito.
struct KnownNameSuggestions: View {
    let query: String
    let people: [Person]
    let pick: (Person) -> Void

    static func matches(_ query: String, in people: [Person]) -> [Person] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        return Array(people.filter { !$0.isDeleted && $0.name.localizedStandardContains(term) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(5))
    }

    var body: some View {
        let matches = Self.matches(query, in: people)
        if !matches.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(matches) { person in
                        Button { pick(person) } label: {
                            Label(person.name, systemImage: "person.crop.circle.badge.checkmark")
                                .lineLimit(1)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(GlassButtonStyle())
                        .accessibilityHint("Já tem rostos mapeados. Pede confirmação.")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }
}

extension View {
    /// Confirma que o rosto é de alguém já mapeado antes de juntá-lo aos rostos dessa pessoa.
    func knownPersonConfirmation(_ person: Binding<Person?>, faceCount: Int = 1,
                                 confirm: @escaping (Person) -> Void) -> some View {
        alert(person.wrappedValue.map { $0.isOwner ? String(localized: "É você?") : String(localized: "É \($0.name)?") } ?? "",
              isPresented: Binding(get: { person.wrappedValue != nil }, set: { if !$0 { person.wrappedValue = nil } }),
              presenting: person.wrappedValue) { known in
            Button(known.isOwner ? String(localized: "Sim, sou eu") : String(localized: "Sim, é \(known.name)")) {
                confirm(known)
            }
            Button("Cancelar", role: .cancel) {}
        } message: { known in
            Text(faceCount == 1
                 ? String(localized: "Este rosto vai ficar junto com os outros rostos de \(known.name).")
                 : String(localized: "Estes rostos vão ficar junto com os outros rostos de \(known.name)."))
        }
    }
}
