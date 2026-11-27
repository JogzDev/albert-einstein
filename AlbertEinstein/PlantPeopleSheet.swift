import RedeKit
import SwiftData
import SwiftUI

struct PlantPeopleSheet: View {
    let tree: Tree
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.name) private var people: [Person]

    private var candidates: [(person: Person, moments: Int)] {
        let (dated, undated) = tree.moments
        let momentByPhoto = Dictionary(uniqueKeysWithValues:
            dated.flatMap { moment in moment.photoIDs.map { ($0, moment.id) } } + undated.map { ($0, $0) })
        return people.filter { !tree.plantedPersonIDs.contains($0.id.uuidString) && !$0.isOwner }
            .compactMap { person in
                let moments = Set(person.faces.filter { $0.photo?.tree == tree }
                    .compactMap { $0.photo.flatMap { momentByPhoto[$0.localIdentifier] } }).count
                return moments == 0 ? nil : (person, moments)
            }.sorted {
                if $0.moments != $1.moments { return $0.moments > $1.moments }
                return $0.person.name.localizedStandardCompare($1.person.name) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Escolha quem cria raízes nesta árvore.")
                        .font(.title3).foregroundStyle(BotanicalStyle.graphite)
                    if candidates.isEmpty {
                        Text("Todas as pessoas com nome nesta árvore já estão plantadas.")
                            .padding(.vertical, 28)
                    }
                    ForEach(Array(candidates.enumerated()), id: \.element.person.id) { index, item in
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.person.name).font(.title(.title2))
                                Group {
                                    if item.moments == 1 { Text("1 momento") }
                                    else { Text("\(item.moments) momentos") }
                                }.font(.subheadline).foregroundStyle(BotanicalStyle.graphite)
                                if index < 3 {
                                    Text("sugerida").font(.caption.weight(.semibold)).foregroundStyle(BotanicalStyle.accent)
                                }
                            }
                            Spacer()
                            Button("Plantar") {
                                PeopleActions(context: context, people: people).plant(item.person, in: tree)
                                dismiss()
                            }
                            .buttonStyle(AccentButtonStyle())
                            .accessibilityLabel("Plantar \(item.person.name)")
                        }
                        .glassPanel()
                    }
                }.padding(24)
            }
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle("Plantar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("OK") { dismiss() }.buttonStyle(GlassButtonStyle()) } }
        }
        .tint(BotanicalStyle.accent)
        .preferredColorScheme(.dark)
        .presentationBackground(BotanicalStyle.sheet)
    }
}
