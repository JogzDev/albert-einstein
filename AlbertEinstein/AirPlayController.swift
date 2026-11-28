#if DEBUG
import SwiftData
import SwiftUI
import UIKit

struct AirPlayController: View {
    let presentation: AirPlayPresentation
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousIdleTimerSetting: Bool?
    @State private var showingPhotos = false

    var body: some View {
        NavigationStack {
            content
                .background { BotanicalPaper().ignoresSafeArea() }
                .navigationTitle(presentation.tree.map { Text($0.name) } ?? Text("Controle da TV"))
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) {
                    if presentation.isPlaying && showingPhotos && presentation.currentPhoto != nil {
                        photoControls
                    }
                }
                .toolbar {
                    if presentation.isPlaying && presentation.tree != nil {
                        ToolbarItem(placement: .topBarLeading) {
                            if showingPhotos {
                                Button("Voltar à rede", systemImage: "chevron.left") {
                                    showingPhotos = false
                                    presentation.displayNetwork()
                                }
                                .labelStyle(.iconOnly)
                            } else {
                                Button("Voltar à floresta", systemImage: "chevron.left") { presentation.select(nil) }
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                    if !presentation.isEnding {
                        ToolbarItem(placement: .topBarTrailing) {
                            if presentation.isConnected {
                                Button("Encerrar", action: presentation.end)
                            } else {
                                Button("Fechar", action: presentation.end)
                            }
                        }
                    }
                }
        }
        .sensoryFeedback(.selection, trigger: presentation.index)
        .onChange(of: presentation.isPlaying && phase == .active, initial: true) { _, keepAwake in
            if keepAwake {
                guard previousIdleTimerSetting == nil else { return }
                previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else {
                restoreIdleTimer()
            }
        }
        .onChange(of: presentation.tree?.persistentModelID) { showingPhotos = false }
        .onDisappear(perform: restoreIdleTimer)
    }

    @ViewBuilder
    private var content: some View {
        if presentation.isPlaying && !presentation.photos.isEmpty {
            if showingPhotos {
                ScrollView { photoRemote }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                networkRemote
            }
        } else {
            List {
                if presentation.isEnding {
                    Section {
                        Text("Para desconectar a TV, abra a Central de Controle e toque em Espelhamento de Tela → Parar Espelhamento.")
                        Button("Retomar apresentação") { presentation.resume() }
                    } header: {
                        Text("Apresentação pausada")
                    }
                } else if !presentation.isConnected {
                    connection
                } else if presentation.tree != nil {
                    Text("Esta árvore ainda não tem fotos.").foregroundStyle(.secondary)
                } else {
                    trees
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var connection: some View {
        Section {
            Label("Conecte o iPhone e a TV à mesma rede Wi-Fi.", systemImage: "wifi")
            Label("Deslize do canto superior direito para abrir a Central de Controle.", systemImage: "arrow.down.right")
            Label("Toque em Espelhamento de Tela, escolha a TV e volte ao app.", systemImage: "rectangle.on.rectangle")
        } header: {
            Label("Conectar por AirPlay", systemImage: "airplay.video")
        }
    }

    private var trees: some View {
        Section {
            if presentation.trees.isEmpty {
                Text("Plante uma árvore para vê-la na TV.").foregroundStyle(.secondary)
            }
            ForEach(presentation.trees) { tree in
                Button {
                    presentation.select(tree)
                } label: {
                    HStack {
                        Image(systemName: "tree.fill").foregroundStyle(BotanicalStyle.accent)
                        Text(tree.name).font(.title(.headline))
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(BotanicalStyle.ink)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(tree.name))
            }
        } header: {
            Text("Árvores")
        }
    }

    private var networkRemote: some View {
        VStack(spacing: 8) {
            FusionNetworkPreview(
                photos: presentation.photos, personOrder: presentation.people.map { $0.id.uuidString },
                graph: presentation.graph, growing: nil, selected: presentation.selection,
                isVisible: true, focusedPhotos: presentation.focusedPhotos, selectPerson: presentation.toggle,
                openPhoto: { id in
                    if let photo = presentation.visiblePhotos.first(where: { $0.localIdentifier == id }) {
                        presentation.preview(photo)
                        showingPhotos = true
                    }
                }
            )
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 16)

            HStack(spacing: 10) {
                if let person = presentation.person {
                    Text(presentation.selectedPeople.map(\.name).joined(separator: ", "))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if presentation.showsFocusedNetwork {
                        photosButton
                        Button("Voltar às pessoas", systemImage: "xmark", action: presentation.showOverview)
                            .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
                    } else {
                        companions(for: person)
                        Button("Ver rede", systemImage: "point.3.connected.trianglepath.dotted", action: presentation.showNetwork)
                            .buttonStyle(AccentButtonStyle())
                            .accessibilityIdentifier("airPlayShowNetwork")
                    }
                } else {
                    Spacer()
                    photosButton
                }
            }
            .frame(minHeight: 62)
            .padding(.horizontal, 18)
            .padding(.bottom, 10)
        }
    }

    private var photosButton: some View {
        Button("Fotos da rede", systemImage: "photo.on.rectangle.angled") { showingPhotos = true }
            .labelStyle(.iconOnly).buttonStyle(GlassButtonStyle())
            .accessibilityIdentifier("airPlayOpenPhotos")
    }

    @ViewBuilder
    private func companions(for person: Person) -> some View {
        let available = presentation.availableCompanions
        if !available.isEmpty {
            Menu {
                if presentation.companion != nil {
                    Button("Só \(person.name)") { presentation.focus(person) }
                }
                ForEach(available) { candidate in
                    let id = candidate.id.uuidString
                    Button {
                        presentation.toggle(id)
                    } label: {
                        if presentation.selection.contains(id) {
                            Label(candidate.name, systemImage: "checkmark")
                        } else {
                            Text(candidate.name)
                        }
                    }
                }
            } label: {
                Image(systemName: "person.2").frame(minWidth: 44, minHeight: 44)
                    .glassEffect(.regular, in: .circle)
            }
            .accessibilityLabel("Em comum")
            .accessibilityIdentifier("airPlayCompanions")
        }
    }

    private var photoRemote: some View {
        let suggestion = presentation.oldestSharedPhoto
        return VStack(alignment: .leading, spacing: 10) {
            if let suggestion, let date = suggestion.date {
                oldestPhotoSuggestion(suggestion, date: date)
            }
            if let photo = presentation.currentPhoto {
                photoPreview(photo, hasSuggestion: suggestion != nil)
            }
        }
        .padding(.vertical, 14)
    }

    private func oldestPhotoSuggestion(_ photo: Photo, date: Date) -> some View {
        Button {
            presentation.preview(photo)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(BotanicalStyle.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(presentation.companion == nil ? "Mais antiga com você" : "Mais antiga em comum")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BotanicalStyle.ink)
                    Text(PhotoCaption.day(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .glassPanel(cornerRadius: 20)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre a prévia no iPhone.")
        .accessibilityIdentifier("oldestSharedPhoto")
        .padding(.horizontal, 20)
    }

    private func photoPreview(_ photo: Photo, hasSuggestion: Bool) -> some View {
        GeometryReader { geometry in
            let side = min(256, max(1, geometry.size.width - 54))
            AirPlayPolaroid(photo: photo, viewport: CGSize(width: side, height: side), isFullSize: false)
                .id(photo.localIdentifier)
                .transition(.opacity)
                .rotationEffect(.degrees(reduceMotion || presentation.isCurrentPhotoOnTV ? 0 : -5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RadialGradient(colors: [BotanicalStyle.accent.opacity(0.17), .clear],
                                   center: .center, startRadius: 24, endRadius: 190)
                }
        }
        .containerRelativeFrame(.vertical) { available, _ in
            max(320, available * (hasSuggestion ? 0.64 : 0.76))
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { value in
            let delta = value.translation
            guard abs(delta.width) > abs(delta.height) * 1.4 else { return }
            presentation.move(delta.width < 0 ? 1 : -1)
        })
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: photo.localIdentifier)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: presentation.isCurrentPhotoOnTV)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Foto atual")
        .accessibilityIdentifier("airPlayPhotoPreview")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: presentation.move(1)
            case .decrement: presentation.move(-1)
            @unknown default: break
            }
        }
    }

    private var photoControls: some View {
        VStack(spacing: 8) {
            Text("\(presentation.index + 1) de \(presentation.visiblePhotos.count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack {
                pageButton("Foto anterior", systemImage: "chevron.left", offset: -1)
                Spacer(minLength: 8)
                Button(presentation.isCurrentPhotoOnTV ? "Voltar ao leque" : "Mostrar na TV",
                       action: presentation.presentCurrentPhoto)
                    .buttonStyle(AccentButtonStyle())
                Spacer(minLength: 8)
                pageButton("Próxima foto", systemImage: "chevron.right", offset: 1)
            }
        }
        .glassPanel()
        .padding([.horizontal, .bottom], 16)
    }

    private func pageButton(_ title: LocalizedStringKey, systemImage: String, offset: Int) -> some View {
        let canMove = presentation.visiblePhotos.indices.contains(presentation.index + offset)
        return Button(title, systemImage: systemImage) { presentation.move(offset) }
            .labelStyle(.iconOnly)
            .frame(minWidth: 54, minHeight: 54)
            .buttonStyle(GlassButtonStyle())
            .disabled(!canMove)
            .opacity(canMove ? 1 : 0.35)
    }

    private func restoreIdleTimer() {
        guard let previousIdleTimerSetting else { return }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
        self.previousIdleTimerSetting = nil
    }
}
#endif
