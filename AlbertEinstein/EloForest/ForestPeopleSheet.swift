#if DEBUG
import SwiftData
import SwiftUI

/// Todas as pessoas da floresta, reconhecidas pelos rostos. Toque renomeia; deslizar apaga.
struct ForestPeopleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Person.name) private var people: [Person]
    @Query(sort: \Tree.createdAt) private var trees: [Tree]
    @State private var renaming: Person?
    @State private var deleting: Person?

    var body: some View {
        NavigationStack {
            List {
                if people.isEmpty {
                    ContentUnavailableView("Ninguém ainda", systemImage: "person.2",
                                           description: Text("Os nomes aparecem depois que você identifica os rostos das fotos de uma rede."))
                        .listRowBackground(Color.clear)
                }
                ForEach(people) { person in
                    Button { renaming = person } label: {
                        HStack(spacing: 14) {
                            if let face = person.faces.first(where: { $0.photo != nil }) {
                                FaceThumbnail(face: face, side: 44).clipShape(Circle())
                            } else {
                                Image(systemName: "person.crop.circle").font(.largeTitle).frame(width: 44, height: 44)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.name).font(.body.weight(.semibold))
                                Text(person.faces.count == 1 ? "1 rosto" : "\(person.faces.count) rostos")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .accessibilityHint("Renomear")
                    .swipeActions {
                        Button("Apagar", systemImage: "trash") { deleting = person }.tint(.red)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Pessoas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
        .presentationBackground(Elo.panel)
        .tint(Elo.leaf)
        .preferredColorScheme(.dark)
        .sheet(item: $renaming) { PersonRenameSheet(person: $0) }
        .confirmationDialog(deleting.map { "Apagar \($0.name)?" } ?? "Apagar pessoa?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { person in
            Button("Apagar pessoa", role: .destructive) { delete(person) }
            Button("Cancelar", role: .cancel) {}
        } message: { person in
            Text("Os rostos de \(person.name) ficam sem nome em todas as árvores e podem ser sugeridos de novo.")
        }
    }

    private func delete(_ person: Person) {
        context.undoManager?.beginUndoGrouping()
        for face in person.faces { face.person = nil }
        for tree in trees { tree.plantedPersonIDs.removeAll { $0 == person.id.uuidString } }
        context.delete(person)
        context.undoManager?.endUndoGrouping()
        deleting = nil
    }
}
#endif
