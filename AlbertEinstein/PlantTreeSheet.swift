import SwiftUI

struct PlantTreeSheet: View {
    let archive: BotanicalTreeArchive
    let plant: (String, TreeSpecies) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var species: TreeSpecies = .ipe

    private var subject: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Plantar uma árvore")
                        .font(.title(.largeTitle))
                        .accessibilityAddTraits(.isHeader)
                    TextField("Assunto", text: $name)
                        .font(.title3)
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.sentences)
                        .submitLabel(.done)
                        .onSubmit { plantTree() }
                        .frame(minHeight: 44)
                        .padding(14)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityLabel("Assunto")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Espécie")
                            .font(.title(.headline))
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                            ForEach(TreeSpecies.allCases) { choice in
                                speciesChoice(choice)
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
            }
            .background(BotanicalStyle.sheet.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(action: plantTree) {
                    Text("Plantar")
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AccentButtonStyle())
                .disabled(subject.isEmpty)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .background(BotanicalStyle.sheet)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", systemImage: "xmark", role: .cancel) { dismiss() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GlassButtonStyle())
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .tint(BotanicalStyle.ink)
        .foregroundStyle(.white)
        .presentationBackground(BotanicalStyle.sheet)
    }

    private func speciesChoice(_ choice: TreeSpecies) -> some View {
        let selected = species == choice
        return Button { species = choice } label: {
            VStack(spacing: 6) {
                BotanicalTreeIllustration(
                    input: .init(species: choice, moments: 30, seed: BotanicalSeed.hash("seedling/\(choice.rawValue)")),
                    archive: archive
                )
                .aspectRatio(240 / 280, contentMode: .fit)
                .frame(height: 142)
                HStack(spacing: 6) {
                    Text(choice.name)
                        .font(.title(.subheadline))
                        .fixedSize(horizontal: false, vertical: true)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(BotanicalStyle.accent)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(10)
            .background(.white.opacity(selected ? 0.08 : 0.035), in: RoundedRectangle(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(selected ? BotanicalStyle.accent : .white.opacity(0.12), lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(choice.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func plantTree() {
        guard !subject.isEmpty else { return }
        plant(subject, species)
        dismiss()
    }
}

#Preview("Plantar uma árvore") {
    PlantTreeSheet(archive: BotanicalTreeArchive()) { _, _ in }
}
