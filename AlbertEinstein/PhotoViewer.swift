import RedeKit
import SwiftData
import SwiftUI
import UIKit

struct PhotoViewer: View {
    let ids: [String]
    let dates: [String: Date]
    let thumbnails: [String: UIImage]
    let polaroid: Bool
    /// A tela cheia aberta a partir de uma polaroid: foto inteira, com o enquadramento original.
    let original: Bool
    let select: (String) -> Void
    let close: () -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.modelContext) private var context
    @Query private var notePhotos: [Photo]
    @State private var currentID: String
    @State private var zoomed = false
    @State private var showingOriginal = false
    /// O recorte da foto atual, para compartilhar.
    @State private var printed: (input: PrintInput, image: UIImage)?
    @State private var showingFaces = false
    @State private var images = PhotoViewerImages()
    @State private var writingOn: Photo?
    @State private var undoNotice: (id: UUID, action: String)?
    @State private var showingCounter = true
    @Namespace private var originalZoom
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Celular deitado: controles flutuando, a foto com a altura toda.
    private var landscape: Bool { verticalSize == .compact }

    init(
        ids: [String], dates: [String: Date], initialID: String,
        thumbnails: [String: UIImage], polaroid: Bool = false, original: Bool = false, select: @escaping (String) -> Void, close: @escaping () -> Void
    ) {
        self.ids = ids
        self.dates = dates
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
        let byID = Dictionary(notePhotos.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let currentPhoto = byID[currentID]
        let currentImage = images.photos[currentID] ?? thumbnails[currentID]
        let input = PrintInput(id: currentID, image: currentImage, faces: faceBoxes(currentPhoto))
        let sharedImage = polaroid ? printed.flatMap { $0.input == input ? $0.image : nil } : currentImage

        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale)
            TabView(selection: $currentID) {
                ForEach(ids, id: \.self) { id in
                    photoPage(id, photo: byID[id])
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
        .safeAreaInset(edge: .top, spacing: 0) { if !landscape { topBar(image: sharedImage) } }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !landscape { bottomBar(photo: currentPhoto) } }
        .overlay { if landscape { landscapeControls(image: sharedImage, photo: currentPhoto) } }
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
        .task(id: input) {
            guard !Task.isCancelled else { return }
            printed = nil
            guard polaroid, let currentImage else { return }
            let result = await PolaroidImages.prepare(currentImage, id: input.id, faces: input.faces)
            guard !Task.isCancelled else { return }
            printed = (input, result)
        }
        .sheet(item: $writingOn) { photo in
            PolaroidNoteEditor(note: PolaroidNote(data: photo.polaroidNote)) { data in
                saveNote(data, on: photo)
            }
        }
        .fullScreenCover(isPresented: $showingOriginal) {
            // A foto original cresce a partir da janela da polaroid e volta para a foto em que se parou.
            PhotoPresentation(sourceID: currentID, namespace: originalZoom) { dismiss in
                PhotoViewer(ids: ids, dates: dates, initialID: currentID, thumbnails: thumbnails, original: true,
                            select: { currentID = $0 }, close: dismiss)
            }
        }
        .onChange(of: currentID) { _, id in
            CoachTips.shared.complete(.swipePhotos)
            zoomed = false
            select(id)
        }
        .task(id: undoNotice?.id) {
            guard undoNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { undoNotice = nil }
        }
        .onDisappear { images.cancel() }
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

    private func topBar(image: UIImage?) -> some View {
        HStack {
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
            Spacer()
            if polaroid || original {
                // sempre no lugar: ao passar de foto a cópia nova leva um instante para ficar pronta,
                // e o botão sumir e voltar nesse intervalo fazia ele piscar
                if let image {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Foto", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 20, height: 44)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(true)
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
            PhotoCloseButton(action: close)
        }
        // margens do HIG: 16 pt das laterais e do topo
        .padding(.horizontal, 16)
        .padding(.top, landscape ? 16 : 8)
    }

    @ViewBuilder private func writeButton(_ photo: Photo?) -> some View {
        if polaroid, let photo {
            Button("Texto", systemImage: "text.cursor") { writingOn = photo }
                .buttonStyle(GlassButtonStyle())
                .accessibilityIdentifier("polaroidWrite")
        }
    }

    @ViewBuilder private var undoButton: some View {
        if let notice = undoNotice, Undo.manager.canUndo, Undo.manager.undoActionName == notice.action {
            Button("Desfazer", systemImage: "arrow.uturn.backward") {
                Undo.manager.undo()
                context.processPendingChanges()
                undoNotice = nil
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

    private func bottomBar(photo: Photo?) -> some View {
        VStack(spacing: 8) {
            tips
            HStack(spacing: 8) {
                pageButton("Foto anterior", symbol: "chevron.left", offset: -1)
                captionText.frame(maxWidth: .infinity)
                pageButton("Próxima foto", symbol: "chevron.right", offset: 1)
            }
            writeButton(photo)
            undoButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    /// Deitado: botões no topo, setas no meio da altura e o contador de passagem embaixo.
    private func landscapeControls(image: UIImage?, photo: Photo?) -> some View {
        ZStack {
            VStack(spacing: 8) {
                topBar(image: image)
                Spacer(minLength: 0)
                // no canto de baixo, ao lado da polaroid: não cobre a data da tarja
                VStack(alignment: .leading, spacing: 8) {
                    tips
                    captionText
                    writeButton(photo)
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

    private func faceBoxes(_ photo: Photo?) -> [CGRect] {
        (photo?.faces ?? []).filter { !$0.isDeleted }.map(\.box)
    }

    private func photoPage(_ id: String, photo: Photo?) -> some View {
        let full = images.photos[id] ?? thumbnails[id]
        let faces = faceBoxes(photo)
        let note = PolaroidNote(data: photo?.polaroidNote).text
        return Group {
            if polaroid {
                GeometryReader { geometry in
                    ViewerPolaroid(width: max(44, min(geometry.size.width - 40, (geometry.size.height - 32) / 1.215)),
                                   date: dates[id] ?? photo?.date, text: note) {
                        ZStack {
                            PolaroidPrint(id: id, image: full, faces: faces)
                                .matchedTransitionSource(id: id, in: originalZoom)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    CoachTips.shared.complete(.openOriginal)
                                    showingOriginal = true
                                }
                            if showingFaces, id == currentID, let full {
                                // a cópia é um quadrado; os rostos seguem o mesmo recorte
                                let side = min(full.size.width, full.size.height)
                                PhotoFaces(photoID: id, imageSize: CGSize(width: side, height: side),
                                           crop: FaceFraming.crop(imageSize: full.size, faces: faces)) {
                                    undoNotice = (UUID(), String(localized: "Renomear"))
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
                                   crop: CGRect(x: 0, y: 0, width: 1, height: 1)) { undoNotice = (UUID(), String(localized: "Renomear")) }
                    }
                }
            }
        }
        .tag(id)
        // Hidden faces keep the page one adjustable element (VoiceOver pages by swiping up/down).
        .accessibilityElement(children: showingFaces || !note.isEmpty ? .contain : .ignore)
        .accessibilityAction(named: Text("Ver foto original")) { if polaroid { showingOriginal = true } }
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

    private func saveNote(_ data: Data?, on photo: Photo) {
        guard !photo.isDeleted, photo.polaroidNote != data else { return }
        let manager = context.undoManager
        let action = String(localized: "Escrever na polaroid")
        manager?.beginUndoGrouping()
        photo.polaroidNote = data
        context.processPendingChanges()
        manager?.setActionName(action)
        manager?.endUndoGrouping()
        undoNotice = (UUID(), action)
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
    @State private var naming = false
    @State private var name = ""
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
                    Button("Nova pessoa…") {
                        faceToName = face
                        name = ""
                        naming = true
                    }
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
        .alert("Nova pessoa", isPresented: $naming) {
            TextField("Nome", text: $name)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .accessibilityLabel("Nome da pessoa")
            Button("Guardar") {
                if let face = faceToName { actions.name([face], as: name) }
                faceToName = nil
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancelar", role: .cancel) { faceToName = nil }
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

/// The crop shown on a full-size polaroid.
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

/// Dragging the caption strip tilts the print.
private struct ViewerPolaroid<Content: View>: View {
    let width: CGFloat
    let date: Date?
    let text: String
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
            PolaroidFooter(width: width, date: date, text: text)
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
