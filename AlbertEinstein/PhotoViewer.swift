import PhotosUI
import RedeKit
import SwiftData
import SwiftUI
import UIKit

/// O que a rede deixa fazer com as fotos abertas: tirar e substituir.
struct PhotoEditing {
    /// O aviso da confirmação (a foto fica na Galeria; quem só aparece nela sai da rede).
    let warning: (Set<String>) -> String
    let remove: (_ ids: Set<String>, _ showUndoInAlbum: Bool) -> Void
    /// Troca a primeira pela segunda (id da Galeria); falso se a nova não servir.
    let replace: (String, String) -> Bool
    let date: (String) -> Date?
}

struct PhotoViewer: View {
    /// As fotos mostradas: começam com as recebidas e mudam ao tirar ou substituir.
    @State private var ids: [String]
    @State private var dates: [String: Date]
    let editing: PhotoEditing?
    let thumbnails: [String: UIImage]
    let polaroid: Bool
    /// A tela cheia aberta a partir de uma polaroid: foto inteira, sem filtro.
    let original: Bool
    let select: (String) -> Void
    let close: () -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.modelContext) private var context
    @Query private var notePhotos: [Photo]
    @State private var currentID: String
    @State private var zoomed = false
    @State private var showingOriginal = false
    /// A cópia filtrada da foto atual, para compartilhar.
    @State private var printed: UIImage?
    @State private var showingFaces = false
    @State private var images = PhotoViewerImages()
    @State private var renameNotice: UUID?
    @State private var showingCounter = true
    @State private var confirmingRemoval = false
    @State private var pickingReplacement = false
    @State private var replacement: PhotosPickerItem?
    @State private var replaceFailed = false
    /// A última foto tirada, para o Desfazer recolocá-la no mesmo lugar.
    @State private var removed: (id: String, index: Int)?
    /// A transição entre a polaroid e a tela cheia (e o quadro de cada janela de foto, para ela sair dali).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom: ZoomSource?
    @State private var zoomProgress: CGFloat = 0
    @State private var windows: [String: CGRect] = [:]
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Celular deitado: controles flutuando, a foto com a altura toda.
    private var landscape: Bool { verticalSize == .compact }

    init(
        ids: [String], dates: [String: Date], initialID: String,
        thumbnails: [String: UIImage], polaroid: Bool = false, original: Bool = false, editing: PhotoEditing? = nil,
        select: @escaping (String) -> Void, close: @escaping () -> Void
    ) {
        _ids = State(initialValue: ids)
        _dates = State(initialValue: dates)
        self.editing = editing
        self.thumbnails = thumbnails
        self.polaroid = polaroid
        self.original = original
        self.select = select
        self.close = close
        _currentID = State(initialValue: initialID)
        let noteIDs = polaroid ? ids : []
        _notePhotos = Query(filter: #Predicate<Photo> { noteIDs.contains($0.localIdentifier) })
    }

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale)
            TabView(selection: $currentID) {
                ForEach(ids, id: \.self) { id in
                    photoPage(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .scrollDisabled(zoomed)
            .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                    guard !zoomed, value.translation.height > 120,
                          value.translation.height > abs(value.translation.width) * 1.5 else { return }
                    close()
                }
            )
            .task(id: PhotoLoadInput(id: currentID, size: size)) {
                images.load(ids: ids, currentID: currentID, size: size)
            }
        }
        // em pé, barras em cima e embaixo; deitado, os controles flutuam e a foto usa a altura toda
        // a tela cheia usa a tela inteira (é onde a transição da polaroid termina), com os botões por cima
        .ignoresSafeArea(.container, edges: original ? .all : [])
        .safeAreaInset(edge: .top, spacing: 0) { if !landscape && !original { topBar } }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !landscape && !original { bottomBar } }
        .overlay {
            Group {
                if landscape {
                    landscapeControls
                } else if original {
                    VStack(spacing: 0) {
                        topBar
                        Spacer(minLength: 0)
                        bottomBar
                    }
                }
            }
            // a tela cheia ocupa a tela toda: os botões descem para fora da barra de status e do indicador
            .padding(.top, original ? Self.deviceInsets.top : 0)
            .padding(.bottom, original ? Self.deviceInsets.bottom : 0)
            .padding(.leading, original ? Self.deviceInsets.left : 0)
            .padding(.trailing, original ? Self.deviceInsets.right : 0)
        }
        .task(id: currentID) {
            // o contador aparece ao abrir e a cada troca de foto, e some sozinho
            guard transientCaption else { return }
            withAnimation(.easeOut(duration: 0.2)) { showingCounter = true }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { showingCounter = false }
        }
        .background {
            if polaroid { PolaroidGrassBackdrop().ignoresSafeArea() }
            else { Color.black.ignoresSafeArea() }
        }
        .foregroundStyle(BotanicalStyle.ink)
        .tint(BotanicalStyle.sage)      // botões de barra iguais ao OK dos Ajustes
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape, close)
        .task(id: PrintInput(id: currentID, image: images.photos[currentID] ?? thumbnails[currentID],
                             faces: faceBoxes(currentID))) {
            printed = nil
            guard polaroid, let full = images.photos[currentID] ?? thumbnails[currentID] else { return }
            let result = await PolaroidImages.prepare(full, id: currentID, faces: faceBoxes(currentID))
            guard !Task.isCancelled else { return }
            printed = result
        }
        .photosPicker(isPresented: $pickingReplacement, selection: $replacement,
                      matching: .all(of: [.images, .not(.screenshots)]), photoLibrary: .shared())
        .onChange(of: replacement) { _, item in if item != nil { replaceCurrent(with: item) } }
        .alert("Essa foto não pode entrar na rede", isPresented: $replaceFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("A rede só guarda fotos em que aparecem pessoas.")
        }
        // a tela cheia é uma camada desta mesma tela (não uma apresentação do sistema): entra e sai sem
        // animação própria, e quem anima nos dois sentidos é o `OriginalZoom`, a partir do recorte da polaroid
        .overlay {
            if showingOriginal {
                PhotoViewer(ids: ids, dates: dates, initialID: currentID, thumbnails: thumbnails, original: true,
                            select: { currentID = $0 }, close: closeOriginal)
                    // a tela inteira, onde a transição termina; os botões dela respeitam as margens do sistema
                    .ignoresSafeArea()
            }
        }
        .overlay {
            if let zoom {
                OriginalZoom(progress: zoomProgress, image: zoom.image, print: zoom.print,
                             crop: zoom.crop, window: zoom.window)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: currentID) { _, id in
            CoachTips.shared.complete(.swipePhotos)
            zoomed = false
            select(id)
        }
        .task(id: renameNotice) {
            guard renameNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { renameNotice = nil }
        }
        .onDisappear { images.cancel() }
    }

    /// As margens do sistema na janela (barra de status, ilha, indicador de início, laterais deitado).
    private static var deviceInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow?.safeAreaInsets ?? .zero
    }

    private func removeCurrent() {
        guard let editing, let index = ids.firstIndex(of: currentID) else { return }
        let id = currentID
        let closesViewer = ids.count == 1
        editing.remove([id], closesViewer)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if closesViewer { return close() }
        ids.remove(at: index)
        currentID = ids[min(index, ids.count - 1)]
        removed = (id, index)
    }

    private func undoRemoval(_ last: (id: String, index: Int)) {
        Undo.manager.undo()
        context.processPendingChanges()
        if !ids.contains(last.id) { ids.insert(last.id, at: min(last.index, ids.count)) }
        currentID = last.id
        removed = nil
    }

    private func replaceCurrent(with item: PhotosPickerItem?) {
        replacement = nil
        guard let editing, let newID = item?.itemIdentifier, let index = ids.firstIndex(of: currentID) else { return }
        guard editing.replace(currentID, newID) else { return replaceFailed = true }
        removed = nil
        if let existing = ids.firstIndex(of: newID) {
            ids.remove(at: index)
            currentID = ids[existing > index ? existing - 1 : existing]
        } else {
            ids[index] = newID
            if let date = editing.date(newID) { dates[newID] = date }
            currentID = newID
        }
    }

    private static let zoomDuration = 0.6

    private func zoomSource() -> ZoomSource? {
        // as páginas têm a mesma moldura: se a da foto atual ainda não foi medida (voltando da tela cheia
        // em outra foto), serve a de qualquer outra
        guard let image = images.photos[currentID] ?? thumbnails[currentID],
              let window = windows[currentID] ?? windows.values.first, window.width > 1 else { return nil }
        let crop = FaceFraming.crop(imageSize: image.size, faces: faceBoxes(currentID))
        let print = PolaroidImages.cached(image, id: currentID, faces: faceBoxes(currentID)) ?? printed
        return ZoomSource(image: image, print: print, crop: crop, window: window)
    }

    /// A foto sai do recorte da janela da polaroid e cresce até a tela cheia; só então a tela cheia entra.
    private func openOriginal() {
        guard !reduceMotion, let source = zoomSource() else {
            // sem a foto carregada (ou com Reduzir Movimento) entra direto, sem subir de baixo
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { showingOriginal = true }
            return
        }
        zoomProgress = 0
        zoom = source
        withAnimation(.easeInOut(duration: Self.zoomDuration)) {
            zoomProgress = 1
        } completion: {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { showingOriginal = true }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                zoom = nil
            }
        }
    }

    /// O caminho de volta: a tela cheia sai na hora e a foto encolhe para a polaroid em que se parou.
    private func closeOriginal() {
        var still = Transaction()
        still.disablesAnimations = true
        guard !reduceMotion, let source = zoomSource() else {
            withTransaction(still) { showingOriginal = false }
            return
        }
        zoomProgress = 1
        zoom = source
        withTransaction(still) { showingOriginal = false }
        withAnimation(.easeInOut(duration: Self.zoomDuration)) {
            zoomProgress = 0
        } completion: {
            zoom = nil
        }
    }

    /// Polaroid e tela cheia: o contador só aparece de passagem (a data fica na tarja da polaroid).
    private var transientCaption: Bool { polaroid || original }

    private var caption: String {
        guard transientCaption else { return PhotoCaption.label(dates[currentID]) }
        let count = String(localized: "\((ids.firstIndex(of: currentID) ?? 0) + 1) de \(ids.count)")
        // na polaroid a data já está na tarja; na tela cheia ela vem junto do contador
        guard original, let date = dates[currentID] else { return count }
        return count + " · " + PhotoCaption.short(date)
    }

    private var captionText: some View {
        Text(caption)
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.85))
            .multilineTextAlignment(.center)
            .opacity(!transientCaption || showingCounter ? 1 : 0)
            .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack {
            // voltar fica onde se espera, no canto de cima à esquerda
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .frame(width: 20, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityLabel("Voltar")
            Spacer()
            if polaroid || original {
                // sempre no lugar: ao passar de foto a cópia nova leva um instante para ficar pronta,
                // e o botão sumir e voltar nesse intervalo fazia ele piscar
                if polaroid, let image = printed {
                    // a polaroid inteira, montada na hora de compartilhar com a foto em alta
                    ShareLink(item: PolaroidExport(id: currentID, date: dates[currentID], faces: faceBoxes(currentID)),
                              preview: SharePreview("Polaroid", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 20, height: 44)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .accessibilityLabel("Compartilhar polaroid")
                } else if !polaroid, let image = images.photos[currentID] ?? thumbnails[currentID] {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Foto", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 20, height: 44)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .accessibilityLabel("Compartilhar foto")
                } else {
                    Button {} label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 20, height: 44)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .accessibilityLabel("Compartilhar foto")
                    .accessibilityHint("Preparando a foto")
                }
            }
            Button {
                showingFaces.toggle()
            } label: {
                Image(systemName: showingFaces ? "person.crop.rectangle.fill" : "person.crop.rectangle")
                    .frame(width: 20, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GlassButtonStyle())
            .accessibilityLabel(showingFaces ? Text("Esconder rostos") : Text("Mostrar rostos"))
            .accessibilityAddTraits(showingFaces ? .isSelected : [])
            if polaroid, editing != nil {
                Menu {
                    Button("Substituir foto…", systemImage: "arrow.triangle.2.circlepath") { pickingReplacement = true }
                    Button("Tirar da rede", systemImage: "minus.circle", role: .destructive) { confirmingRemoval = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 20, height: 44).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(GlassButtonStyle())
                .accessibilityLabel("Mais opções")
                .confirmationDialog("Tirar esta foto da rede?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                    Button("Tirar da rede", role: .destructive) { removeCurrent() }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text(editing?.warning([currentID]) ?? "")
                }
            }
        }
        // margens do HIG: 16 pt das laterais e do topo
        .padding(.horizontal, 16)
        .padding(.top, landscape ? 16 : 8)
    }

    @ViewBuilder private var undoButton: some View {
        if let removed {
            Button("Desfazer", systemImage: "arrow.uturn.backward") { undoRemoval(removed) }
                .buttonStyle(GlassButtonStyle())
                .task(id: removed.id) {
                    try? await Task.sleep(for: .seconds(6))
                    if !Task.isCancelled { self.removed = nil }
                }
        } else if renameNotice != nil, Undo.manager.canUndo,
           Undo.manager.undoActionName == String(localized: "Renomear") {
            Button("Desfazer", systemImage: "arrow.uturn.backward") {
                Undo.manager.undo()
                context.processPendingChanges()
                renameNotice = nil
            }
            .buttonStyle(GlassButtonStyle())
        }
    }

    @ViewBuilder private var tips: some View {
        if polaroid {
            CoachTipView(tips: ids.count > 1 ? [.openOriginal, .swipePhotos] : [.openOriginal])
                .allowsHitTesting(false)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            tips
            HStack(spacing: 8) {
                pageButton("Foto anterior", symbol: "chevron.left", offset: -1)
                captionText.frame(maxWidth: .infinity)
                pageButton("Próxima foto", symbol: "chevron.right", offset: 1)
            }
            undoButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    /// Deitado: botões no topo, setas no meio da altura e o contador de passagem embaixo.
    private var landscapeControls: some View {
        ZStack {
            VStack(spacing: 8) {
                topBar
                Spacer(minLength: 0)
                // no canto de baixo, ao lado da polaroid: não cobre a data da tarja
                VStack(alignment: .leading, spacing: 8) {
                    tips
                    captionText
                    undoButton
                }
                .frame(maxWidth: 240, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 16)
            HStack {
                pageButton("Foto anterior", symbol: "chevron.left", offset: -1)
                Spacer(minLength: 0)
                pageButton("Próxima foto", symbol: "chevron.right", offset: 1)
            }
            .padding(.horizontal, 16)
        }
    }

    private func faceBoxes(_ id: String) -> [CGRect] {
        (notePhotos.first { $0.localIdentifier == id }?.faces ?? []).filter { !$0.isDeleted }.map(\.box)
    }

    private func photoPage(_ id: String) -> some View {
        let full = images.photos[id] ?? thumbnails[id]
        return Group {
            if polaroid {
                GeometryReader { geometry in
                    ViewerPolaroid(width: max(44, min(geometry.size.width - 40, (geometry.size.height - 32) / 1.215)),
                                   caption: dates[id].map(PhotoCaption.short)) {
                        ZStack {
                            PolaroidPrint(id: id, image: full, faces: faceBoxes(id))
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { windows[id] = $0 }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    CoachTips.shared.complete(.openOriginal)
                                    openOriginal()
                                }
                            if showingFaces, id == currentID, let full {
                                // a cópia é um quadrado; os rostos seguem o mesmo recorte
                                let side = min(full.size.width, full.size.height)
                                PhotoFaces(photoID: id, imageSize: CGSize(width: side, height: side),
                                           crop: FaceFraming.crop(imageSize: full.size, faces: faceBoxes(id))) {
                                    renameNotice = UUID()
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ZStack {
                    if full == nil {
                        PhotoPlaceholder().padding(.horizontal, original ? 0 : 24)
                    }
                    ZoomablePhoto(
                        image: full, active: id == currentID,
                        zoomChanged: { value in if id == currentID { zoomed = value } }
                    )
                    if showingFaces, !zoomed, id == currentID, let full {
                        PhotoFaces(photoID: id, imageSize: full.size,
                                   crop: CGRect(x: 0, y: 0, width: 1, height: 1)) { renameNotice = UUID() }
                    }
                }
            }
        }
        .tag(id)
        // Hidden faces keep the page one adjustable element (VoiceOver pages by swiping up/down).
        .accessibilityElement(children: showingFaces ? .contain : .ignore)
        .accessibilityAction(named: Text("Ver foto original")) { if polaroid { openOriginal() } }
        .accessibilityLabel(PhotoCaption.label(dates[id]))
        .accessibilityValue("\((ids.firstIndex(of: id) ?? 0) + 1) de \(ids.count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
    }

    private func pageButton(_ label: LocalizedStringKey, symbol: String, offset: Int) -> some View {
        let index = ids.firstIndex(of: currentID) ?? 0
        return Button { move(offset) } label: {
            Image(systemName: symbol)
                .frame(width: 20, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassButtonStyle())
        .disabled(!ids.indices.contains(index + offset))
        .opacity(ids.indices.contains(index + offset) ? 1 : 0.35)
        .accessibilityLabel(Text(label))
    }

    private func move(_ offset: Int) {
        guard let index = ids.firstIndex(of: currentID), ids.indices.contains(index + offset) else { return }
        currentID = ids[index + offset]
    }
}

/// Face boxes are already upright, like UIImage.size (which accounts for imageOrientation).
/// Only Vision's lower-left origin needs flipping; rotating the boxes again would misalign them.
/// Dar nome a um rosto: ao digitar, aparecem as pessoas já nomeadas; escolher uma pede confirmação.
private struct NewPersonSheet: View {
    let people: [Person]
    let name: (String) -> Void
    let assign: (Person) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var known: Person?
    @FocusState private var typing: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let matches = KnownNameSuggestions.matches(text, in: people)
        NavigationStack {
            Form {
                TextField("Nome", text: $text)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($typing)
                    .onSubmit(save)
                    .accessibilityLabel("Nome da pessoa")
                if !matches.isEmpty {
                    Section("Já mapeadas") {
                        ForEach(matches) { person in
                            Button {
                                typing = false
                                known = person
                            } label: {
                                Label(person.name, systemImage: "person.crop.circle.badge.checkmark")
                                    .foregroundStyle(BotanicalStyle.ink)
                            }
                            .accessibilityHint("Pede confirmação antes de juntar o rosto a esta pessoa.")
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle("Nova pessoa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", action: save).disabled(trimmed.isEmpty)
                }
            }
        }
        .knownPersonConfirmation($known) { person in
            assign(person)
            dismiss()
        }
        .task { typing = true }
        .presentationDetents([.medium])
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        name(trimmed)
        dismiss()
    }
}

private struct PhotoFaces: View {
    let imageSize: CGSize
    /// A parte da foto que está na tela, em fração e com origem no alto.
    let crop: CGRect
    let didRename: () -> Void
    @Environment(\.modelContext) private var context
    @Query private var photos: [Photo]
    @Query(sort: \Person.name) private var people: [Person]
    @State private var faceToName: Face?
    @State private var renameTarget: Person?
    @ScaledMetric(relativeTo: .caption) private var labelFontSize = 12

    init(photoID: String, imageSize: CGSize, crop: CGRect, didRename: @escaping () -> Void) {
        self.imageSize = imageSize
        self.crop = crop
        self.didRename = didRename
        _photos = Query(filter: #Predicate<Photo> { $0.localIdentifier == photoID })
    }

    /// Caixa do rosto (origem embaixo, foto inteira) para a do recorte (origem no alto).
    private func inCrop(_ box: CGRect) -> CGRect {
        CGRect(x: (box.minX - crop.minX) / crop.width, y: (1 - box.maxY - crop.minY) / crop.height,
               width: box.width / crop.width, height: box.height / crop.height)
    }

    var body: some View {
        GeometryReader { geometry in
            let fitted = PhotoFit.rect(imageSize: imageSize, viewport: geometry.size)
            // quem ficou fora do recorte não aparece aqui
            let faces = (photos.first?.faces ?? []).filter {
                !$0.isDeleted && CGRect(x: 0, y: 0, width: 1, height: 1)
                    .contains(CGPoint(x: inCrop($0.box).midX, y: inCrop($0.box).midY))
            }
            let rects = faces.map { face in
                let box = inCrop(face.box)
                return CGRect(x: fitted.minX + box.minX * fitted.width, y: fitted.minY + box.minY * fitted.height,
                              width: box.width * fitted.width, height: box.height * fitted.height)
            }
            let labelFont = UIFont.systemFont(ofSize: labelFontSize, weight: .semibold)
            let labelHeight = ceil(labelFont.lineHeight) + 8
            let sizes: [CGSize?] = faces.map { face in
                face.person.map { person in
                    let width = ceil((person.name as NSString).size(withAttributes: [.font: labelFont]).width) + 14
                    return CGSize(width: min(160, width), height: labelHeight)
                }
            }
            let labels = FaceLabelLayout.place(faces: rects, sizes: sizes, in: fitted)
            ForEach(Array(zip(faces, rects)), id: \.0.id) { face, rect in
                let center = CGPoint(
                    x: min(max(rect.midX, 22), geometry.size.width - 22),
                    y: min(max(rect.midY, 22), geometry.size.height - 22)
                )
                Menu {
                    if let person = face.person {
                        Button("Renomear", systemImage: "pencil") { renameTarget = person }
                    }
                    ForEach(people) { person in
                        Button { actions.assign([face], to: person) } label: {
                            Text(verbatim: person.name)
                        }
                    }
                    Button("Nova pessoa…") { faceToName = face }
                    if let person = face.person {
                        Button("Não é \(person.name)") { actions.unassign(face) }
                    }
                } label: {
                    Rectangle()
                        .strokeBorder(BotanicalStyle.accent, lineWidth: 1.5)
                        .frame(width: rect.width, height: rect.height)
                        // Keep the full touch target on screen without moving the face outline.
                        .offset(x: rect.midX - center.x, y: rect.midY - center.y)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(BotanicalStyle.ink)
                .accessibilityLabel(face.person.map { Text(verbatim: $0.name) } ?? Text("Rosto sem nome"))
                .position(center)
            }
            ForEach(faces.indices, id: \.self) { index in
                if let person = faces[index].person, let label = labels[index] {
                    nameBadge(person.name, frame: label, face: rects[index])
                }
            }
        }
        .sheet(item: $faceToName) { face in
            NewPersonSheet(people: people) { name in
                actions.name([face], as: name)
            } assign: { known in
                actions.assign([face], to: known)
            }
        }
        .sheet(item: $renameTarget) { PersonRenameSheet(person: $0, didRename: didRename) }
    }

    private func nameBadge(_ name: String, frame: CGRect, face: CGRect) -> some View {
        let start = CGPoint(x: max(face.minX, min(face.maxX, frame.midX)),
                            y: max(face.minY, min(face.maxY, frame.midY)))
        let end = CGPoint(x: max(frame.minX, min(frame.maxX, face.midX)),
                          y: max(frame.minY, min(frame.maxY, face.midY)))
        return ZStack {
            Path { path in
                path.move(to: start)
                path.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2 + 2,
                                                            y: (start.y + end.y) / 2 - 2))
            }
            .stroke(BotanicalStyle.glow.opacity(0.8), lineWidth: 1)
            Text(verbatim: name)
                .font(.system(size: labelFontSize, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(width: frame.width, height: frame.height)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .position(x: frame.midX, y: frame.midY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var actions: PeopleActions { PeopleActions(context: context, people: people) }
}

/// A polaroid para compartilhar: a foto em alta resolução com o filtro, na moldura com a data,
/// sem o reflexo do plástico. Só é montada quando a pessoa escolhe para onde mandar.
struct PolaroidExport: Transferable {
    let id: String
    let date: Date?
    let faces: [CGRect]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { try await $0.render() }
            .suggestedFileName("Polaroid.jpg")
    }

    private static let width: CGFloat = 400
    private static let maxPhotoPixels: CGFloat = 2000

    func render() async throws -> Data {
        let side = Self.maxPhotoPixels * 1.6        // a foto inteira, folgada para o recorte quadrado
        guard let full = await PhotoLibrary.image(for: id, size: CGSize(width: side, height: side),
                                                  contentMode: .aspectFit) else { throw CocoaError(.fileReadUnknown) }
        let (id, faces) = (id, faces)
        let print = await Task.detached(priority: .userInitiated) {
            let square = FaceFraming.cropped(full, faces: faces)
            return PolaroidFilter.apply(to: square, seed: id) ?? square
        }.value
        guard let data = await Self.compose(print, date: date) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    @MainActor private static func compose(_ print: UIImage, date: Date?) -> Data? {
        let card = Polaroid(width: width, glossy: true, reflects: false, date: date) {
            Image(uiImage: print).resizable().scaledToFill()
        }
        // fundo do papel nos cantos: o JPEG não tem transparência
        .background(BotanicalStyle.polaroidPaper)
        let renderer = ImageRenderer(content: card)
        let photoSide = width * (1 - 0.11)
        let pixels = min(print.size.width * print.scale, maxPhotoPixels)
        renderer.scale = max(pixels / photoSide, 2)
        return renderer.uiImage?.jpegData(compressionQuality: 0.92)
    }
}

private struct PrintInput: Equatable {
    let id: String
    let source: ObjectIdentifier?
    let faces: [CGRect]

    init(id: String, image: UIImage?, faces: [CGRect]) {
        self.id = id
        self.source = image.map(ObjectIdentifier.init)
        self.faces = faces
    }
}

/// A foto filtrada dentro da polaroid grande.
private struct PolaroidPrint: View {
    let id: String
    let image: UIImage?
    let faces: [CGRect]
    @State private var printed: UIImage?

    var body: some View {
        let input = PrintInput(id: id, image: image, faces: faces)
        let ready = image.flatMap { PolaroidImages.cached($0, id: id, faces: faces) ?? printed }
        Color.clear
            .overlay {
                if let ready {
                    Image(uiImage: ready).resizable().scaledToFill()
                } else {
                    PhotoPlaceholder()
                }
            }
            .clipped()
            .task(id: input) {
                guard let image else {
                    printed = nil
                    return
                }
                let result = await PolaroidImages.prepare(image, id: input.id, faces: input.faces)
                guard !Task.isCancelled else { return }
                printed = result
            }
    }
}

/// A polaroid da tela cheia: moldura padrão, sem nada escrito. Arrastar a faixa de baixo a inclina.
private struct ZoomSource {
    let image: UIImage
    /// A cópia filtrada, como aparece na polaroid: começa por cima e some no caminho.
    let print: UIImage?
    /// O recorte da polaroid, em frações da foto (0...1).
    let crop: CGRect
    /// A janela da polaroid na tela.
    let window: CGRect
}

/// Entre a polaroid e a tela cheia: a foto original começa exatamente no recorte e no lugar da janela da
/// polaroid e cresce até caber na tela inteira, enquanto o recorte se abre, o filtro some e o fundo escurece.
/// Nada salta de posição.
private struct OriginalZoom: View, Animatable {
    var progress: CGFloat
    let image: UIImage
    let print: UIImage?
    let crop: CGRect
    let window: CGRect

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            let p = min(max(progress, 0), 1)
            let size = image.size
            // começo: a parte recortada da foto ocupa a janela
            let scale = window.width / max(crop.width * size.width, 1)
            let start = CGRect(x: window.minX - crop.minX * size.width * scale,
                               y: window.minY - crop.minY * size.height * scale,
                               width: size.width * scale, height: size.height * scale)
            // fim: a foto inteira, centralizada como na tela cheia
            let end = PhotoFit.rect(imageSize: size, viewport: geometry.size)
            let photo = Self.mix(start, end, p)
            let visible = Self.mix(window, end, p)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(Double(p))
                Image(uiImage: image)
                    .resizable()
                    .frame(width: photo.width, height: photo.height)
                    .offset(x: photo.minX, y: photo.minY)
                    .mask(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 6 * (1 - p), style: .continuous)
                            .frame(width: visible.width, height: visible.height)
                            .offset(x: visible.minX, y: visible.minY)
                    }
                if let print {
                    Image(uiImage: print)
                        .resizable()
                        .frame(width: visible.width, height: visible.height)
                        .clipShape(RoundedRectangle(cornerRadius: 6 * (1 - p), style: .continuous))
                        .offset(x: visible.minX, y: visible.minY)
                        .opacity(Double(1 - min(1, p * 2.2)))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    private static func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}

private struct ViewerPolaroid<Content: View>: View {
    let width: CGFloat
    /// A data, escrita no meio da tarja branca.
    var caption: String? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt: CGSize = .zero
    /// Ao aparecer, a luz passa uma vez pelo cartão.
    @State private var sweep: CGFloat = -0.9

    var body: some View {
        Polaroid(width: width, glossy: true,
                 shine: (reduceMotion ? 0 : sweep) + tilt.width * 0.45 - tilt.height * 0.25) {
            content()
        } strip: {
            ZStack {
                if let caption {
                    Text(caption)
                        .font(.system(size: max(11, width * 0.052), weight: .medium, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(Text(caption))
                }
                Color.clear
            }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard !reduceMotion else { return }
                        tilt = CGSize(width: max(-1, min(1, value.translation.width / 85)),
                                      height: max(-1, min(1, value.translation.height / 65)))
                    }
                    .onEnded { _ in withAnimation(.easeOut(duration: 0.26)) { tilt = .zero } })
        }
        .rotation3DEffect(.degrees(Double(tilt.width) * 13), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(Double(-tilt.height) * 10), axis: (x: 1, y: 0, z: 0))
        .shadow(color: .black.opacity(0.48), radius: 20, y: 12)
        .onAppear { withAnimation(.easeOut(duration: 1.2).delay(0.15)) { sweep = 0 } }
    }
}

enum PhotoFit {
    static func rect(imageSize: CGSize, viewport: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (viewport.width - size.width) / 2, y: (viewport.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

private struct PhotoLoadInput: Equatable {
    let id: String
    let size: CGSize
}

/// At most three screen-size requests/images survive a page change. No timers or disk cache.
@Observable
private final class PhotoViewerImages {
    var photos: [String: UIImage] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var size: CGSize = .zero

    func load(ids: [String], currentID: String, size: CGSize) {
        guard let index = ids.firstIndex(of: currentID) else { return }
        if self.size != size {
            cancel()
            self.size = size
        }
        let nearby = Set(ids[max(0, index - 1)...min(ids.count - 1, index + 1)])
        for id in Array(tasks.keys) where !nearby.contains(id) {
            tasks.removeValue(forKey: id)?.cancel()
            photos.removeValue(forKey: id)
        }
        // Start the visible image before prefetching either neighbour.
        for id in [currentID] + nearby.subtracting([currentID]).sorted() where tasks[id] == nil {
            tasks[id] = Task { [weak self] in
                for await image in PhotoLibrary.images(for: id, size: size) {
                    guard !Task.isCancelled else { return }
                    self?.photos[id] = image
                }
            }
        }
    }

    func cancel() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        photos.removeAll()
    }
}

/// UIScrollView gives pinch, pan and double-tap the same bounds and physics as the system.
private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage?
    let active: Bool
    let zoomChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PhotoScrollView {
        let scroll = PhotoScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        scroll.imageView.contentMode = .scaleAspectFit
        scroll.imageView.isAccessibilityElement = false
        scroll.addSubview(scroll.imageView)
        scroll.panGestureRecognizer.isEnabled = false
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: PhotoScrollView, context: Context) {
        context.coordinator.zoomChanged = zoomChanged
        if scroll.imageView.image !== image {
            scroll.imageView.image = image
            scroll.setNeedsLayout()
        }
        if !active && scroll.zoomScale != 1 { scroll.setZoomScale(1, animated: false) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(zoomChanged: zoomChanged) }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var zoomChanged: (Bool) -> Void

        init(zoomChanged: @escaping (Bool) -> Void) { self.zoomChanged = zoomChanged }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? PhotoScrollView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let scroll = scrollView as? PhotoScrollView else { return }
            scroll.centerImage()
            let zoomed = scroll.zoomScale > 1.01
            scroll.panGestureRecognizer.isEnabled = zoomed
            zoomChanged(zoomed)
        }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = recognizer.view as? PhotoScrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: scroll.imageView)
                let width = scroll.bounds.width / 2.5
                let height = scroll.bounds.height / 2.5
                scroll.zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: true)
            }
        }
    }
}

private final class PhotoScrollView: UIScrollView {
    let imageView = UIImageView()
    private var viewport: CGSize = .zero
    private var photoSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let imageSize = imageView.image?.size ?? .zero
        guard bounds.size != viewport || (zoomScale == 1 && imageSize != photoSize) else { return }
        viewport = bounds.size
        photoSize = imageSize
        setZoomScale(1, animated: false)
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let fitted = PhotoFit.rect(imageSize: imageSize, viewport: bounds.size).size
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
        centerImage()
    }

    func centerImage() {
        contentInset = UIEdgeInsets(
            top: max(0, (bounds.height - imageView.frame.height) / 2), left: max(0, (bounds.width - imageView.frame.width) / 2),
            bottom: max(0, (bounds.height - imageView.frame.height) / 2), right: max(0, (bounds.width - imageView.frame.width) / 2)
        )
    }
}

#Preview("Foto · indisponível") {
    PhotoViewer(
        ids: ["example-1", "example-2"], dates: ["example-1": .now], initialID: "example-1",
        thumbnails: [:], select: { _ in }, close: {}
    )
}
