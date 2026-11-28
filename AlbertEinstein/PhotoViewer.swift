import RedeKit
import SwiftData
import SwiftUI
import UIKit

struct PhotoViewer: View {
    let ids: [String]
    let dates: [String: Date]
    let thumbnails: [String: UIImage]
    let polaroid: Bool
    let select: (String) -> Void
    let close: () -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.modelContext) private var context
    @Query private var notePhotos: [Photo]
    @State private var currentID: String
    @State private var zoomed = false
    @State private var showingFaces = false
    @State private var images = PhotoViewerImages()
    @State private var writingOn: Photo?
    @State private var renameNotice: UUID?

    init(
        ids: [String], dates: [String: Date], initialID: String,
        thumbnails: [String: UIImage], polaroid: Bool = false, select: @escaping (String) -> Void, close: @escaping () -> Void
    ) {
        self.ids = ids
        self.dates = dates
        self.thumbnails = thumbnails
        self.polaroid = polaroid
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
        .safeAreaInset(edge: .top, spacing: 0) {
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
                if polaroid, let image = images.photos[currentID] ?? thumbnails[currentID] {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Foto", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 20, height: 44)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .accessibilityLabel("Compartilhar foto")
                }
                PhotoCloseButton(action: close)
            }
            .padding(.horizontal, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    pageButton("Foto anterior", symbol: "chevron.left", offset: -1)
                    Text(polaroid
                         ? String(localized: "\((ids.firstIndex(of: currentID) ?? 0) + 1) de \(ids.count)")
                         : PhotoCaption.label(dates[currentID]))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    pageButton("Próxima foto", symbol: "chevron.right", offset: 1)
                }
                if polaroid, let photo = notePhotos.first(where: { $0.localIdentifier == currentID }) {
                    Button("Escrever", systemImage: "signature") { writingOn = photo }
                        .buttonStyle(GlassButtonStyle())
                        .accessibilityIdentifier("polaroidWrite")
                }
                if renameNotice != nil, Undo.manager.canUndo,
                   Undo.manager.undoActionName == String(localized: "Renomear") {
                    Button("Desfazer", systemImage: "arrow.uturn.backward") {
                        Undo.manager.undo()
                        context.processPendingChanges()
                        renameNotice = nil
                    }
                    .buttonStyle(GlassButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background {
            #if DEBUG
            if polaroid { PolaroidGrassBackdrop().ignoresSafeArea() }
            else { Color.black.ignoresSafeArea() }
            #else
            Color.black.ignoresSafeArea()
            #endif
        }
        .foregroundStyle(BotanicalStyle.ink)
        .tint(BotanicalStyle.ink)
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape, close)
        .onChange(of: currentID) { _, id in
            zoomed = false
            select(id)
        }
        .sheet(item: $writingOn) { photo in
            PolaroidNoteEditor(note: PolaroidNote(data: photo.polaroidNote)) { data in
                saveNote(data, on: photo)
            }
        }
        .task(id: renameNotice) {
            guard renameNotice != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { renameNotice = nil }
        }
        .onDisappear { images.cancel() }
    }

    private func photoPage(_ id: String) -> some View {
        let image = images.photos[id] ?? thumbnails[id]
        let page = ZStack {
            if image == nil {
                PhotoPlaceholder().padding(.horizontal, polaroid ? 0 : 24)
            }
            ZoomablePhoto(
                image: image, active: id == currentID,
                zoomChanged: { value in if id == currentID { zoomed = value } }
            )
            if showingFaces, !zoomed, id == currentID, let image {
                PhotoFaces(photoID: id, imageSize: image.size) { renameNotice = UUID() }
            }
        }
        return Group {
            if polaroid {
                GeometryReader { geometry in
                    let available = CGSize(width: max(44, geometry.size.width - 52),
                                           height: max(44, geometry.size.height - 111))
                    let fit = PhotoFit.rect(imageSize: image?.size ?? CGSize(width: 1, height: 1),
                                            viewport: available).size
                    let note = notePhotos.first { $0.localIdentifier == id }?.polaroidNote
                    AlbumPolaroidFrame(caption: dates[id].map(PhotoCaption.day), interactive: true, photoSize: fit,
                                       noteData: note) {
                        page
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                page
            }
        }
        .tag(id)
        // Hidden faces keep the page one adjustable element (VoiceOver pages by swiping up/down).
        .accessibilityElement(children: showingFaces || (polaroid && notePhotos.contains {
            $0.localIdentifier == id && $0.polaroidNote != nil
        }) ? .contain : .ignore)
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
        manager?.beginUndoGrouping()
        photo.polaroidNote = data
        context.processPendingChanges()
        manager?.setActionName(String(localized: "Escrever na polaroid"))
        manager?.endUndoGrouping()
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
    let didRename: () -> Void
    @Environment(\.modelContext) private var context
    @Query private var photos: [Photo]
    @Query(sort: \Person.name) private var people: [Person]
    @State private var faceToName: Face?
    @State private var renameTarget: Person?
    @State private var naming = false
    @State private var name = ""
    @ScaledMetric(relativeTo: .caption) private var labelFontSize = 12

    init(photoID: String, imageSize: CGSize, didRename: @escaping () -> Void) {
        self.imageSize = imageSize
        self.didRename = didRename
        _photos = Query(filter: #Predicate<Photo> { $0.localIdentifier == photoID })
    }

    var body: some View {
        GeometryReader { geometry in
            let fitted = PhotoFit.rect(imageSize: imageSize, viewport: geometry.size)
            let faces = (photos.first?.faces ?? []).filter { !$0.isDeleted }
            let rects = faces.map { face in
                let box = face.box
                return CGRect(x: fitted.minX + box.minX * fitted.width,
                              y: fitted.minY + (1 - box.maxY) * fitted.height,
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
