import SwiftData
import SwiftUI

struct ForestView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Tree.createdAt) private var trees: [Tree]
    @Namespace private var treeTransition
    @State private var artwork = BotanicalTreeArchive()
    @State private var isPlanting = false
    @State private var treeToDelete: Tree?
    @State private var path: [Tree] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Floresta")
                            .font(.title(.largeTitle))
                            .foregroundStyle(.white)
                            .accessibilityAddTraits(.isHeader)
                        Text("Plante uma árvore para guardar o que importa.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    if Undo.isSessionOnly {
                        Text("Não foi possível abrir suas árvores. As mudanças desta sessão não ficam guardadas.")
                            .font(.body)
                            .foregroundStyle(BotanicalStyle.graphite)
                    }
                    if trees.isEmpty {
                        Button { isPlanting = true } label: {
                            Label("Plantar a primeira árvore", systemImage: "leaf.fill")
                        }
                        .buttonStyle(AccentButtonStyle())
                        .frame(maxWidth: .infinity, minHeight: 280)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .center, spacing: 36) {
                            ForEach(trees) { tree in
                                specimen(tree)
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationDestination(for: Tree.self) { tree in
                TreeView(tree: tree, artwork: artwork)
                    .navigationTransition(.zoom(sourceID: tree.persistentModelID, in: treeTransition))
            }
            .toolbar {
                Button("Nova árvore", systemImage: "plus") { isPlanting = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(GlassButtonStyle())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .sheet(isPresented: $isPlanting) {
                PlantTreeSheet(archive: artwork) { name, species in
                    context.insert(Tree(name: name, species: species.rawValue))
                }
            }
            .confirmationDialog(
                "Apagar árvore?",
                isPresented: Binding(get: { treeToDelete != nil }, set: { if !$0 { treeToDelete = nil } }),
                titleVisibility: .visible,
                presenting: treeToDelete
            ) { tree in
                Button("Apagar \(tree.name)", role: .destructive) { context.deleteTree(tree) }
            } message: { _ in
                Text("As fotos saem do app, mas continuam na Galeria.")
            }
        }
        // Observe the NavigationStack, so pushing a tree or moment keeps library observation alive.
        .task {
            #if DEBUG
            await FaceStats.runIfRequested(in: context)
            await FaceExport.runIfRequested(in: context)
            if FaceIndex.ReanalysisRepro.isRequested {
                FaceIndex.ReanalysisRepro.run()
                return
            }
            if GalleryRepro.isRequested {
                await GalleryRepro.run()
                return
            }
            await FaceBench.runIfRequested()
            if let tree = await DemoTree.prepare(in: context) { path = [tree] }
            if UserDefaults.standard.bool(forKey: "demoSynthetic") { return }
            #endif
            for await _ in PhotoLibrary.changes() {
                await GalleryReconciler.refresh(in: context)
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                #if DEBUG
                // Debug harnesses own their data/analysis and must not race normal maintenance.
                if FaceStats.isRequested || FaceExport.isRequested || FaceIndex.ReanalysisRepro.isRequested || GalleryRepro.isRequested || UserDefaults.standard.bool(forKey: "demoSynthetic")
                    || UserDefaults.standard.integer(forKey: "faceBench") > 0 { return }
                #endif
                Task { await GalleryReconciler.refresh(in: context) }
            }
        }
        .preferredColorScheme(.dark)
        .tint(BotanicalStyle.ink)
        .foregroundStyle(BotanicalStyle.ink)
    }

    private func specimen(_ tree: Tree) -> some View {
        let moments = tree.moments
        let count = moments.dated.count + moments.undated.count
        let input = BotanicalTreeDrawing.Input(tree: tree, momentCount: count)
        return Button { path.append(tree) } label: {
            VStack(spacing: 9) {
                BotanicalTreeIllustration(input: input, archive: artwork)
                    .aspectRatio(240 / 280, contentMode: .fit)
                    .matchedTransitionSource(id: tree.persistentModelID, in: treeTransition)
                VStack(spacing: 4) {
                    Text(verbatim: tree.name)
                        .font(.title(.headline))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(input.species.name)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    momentCountText(count)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(tree.name), \(String(localized: input.species.name).lowercased()), \(momentCountText(count))"))
        .contextMenu {
            Button("Apagar", systemImage: "trash", role: .destructive) { treeToDelete = tree }
        }
    }
}

func momentCountText(_ count: Int) -> Text {
    switch count {
    case 0: Text("Nenhum momento")
    case 1: Text("1 momento")
    default: Text("\(count) momentos")
    }
}

#Preview("Floresta · quatro espécies") {
    ForestView()
        .modelContainer(ForestPreview.container())
}

/// Fake references exist only in this in-memory preview, with dates two days apart.
private enum ForestPreview {
    static func container() -> ModelContainer {
        let container = try! ModelContainer(for: Tree.self, Person.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let names = ["Família", "Caminhos", "Amigos", "Verões"]
        let counts = [30, 12, 5, 0]
        for (index, species) in TreeSpecies.allCases.enumerated() {
            let tree = Tree(name: names[index], species: species.rawValue)
            tree.createdAt = Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(index))
            container.mainContext.insert(tree)
            for moment in 0..<counts[index] {
                let photo = Photo(
                    localIdentifier: "preview-\(index)-\(moment)",
                    date: Date(timeIntervalSinceReferenceDate: 800_000_000 - Double(moment) * 172_800),
                    latitude: nil, longitude: nil, tree: tree
                )
                photo.analysisVersion = FaceAnalyzer.analysisVersion
                container.mainContext.insert(photo)
            }
        }
        return container
    }
}
