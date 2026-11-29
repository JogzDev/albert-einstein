#if DEBUG
import RedeKit
import SwiftData
import SwiftUI

struct AlbumNetworkHub: Equatable {
    let position: CGPoint
    let diameter: CGFloat
}

struct FusionNetworkPreview: View {
    let photos: [Photo]
    let personOrder: [String]
    let graph: AlbumGraph
    let growing: String?
    let selected: [String]
    let isVisible: Bool
    var showsForest = false
    var isInteractive = true
    var focusedPhotos: [AlbumGraph.Photo] = []
    var locatedPerson: String?
    var photoTransition: Namespace.ID?
    var hubChanged: ((AlbumNetworkHub) -> Void)?
    var selectPerson: ((String) -> Void)?
    var renamePerson: ((Person) -> Void)?
    var openPhoto: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var prepared: Prepared?
    @State private var preparedRequest: Request?
    @State private var camera: AlbumNetworkCamera?
    @GestureState private var motion = Motion()

    private struct Request: Equatable, Sendable {
        let ids: [String]
        let photos: [AlbumGraph.Photo]
        let pairCounts: [AlbumGraph.Pair: Int]
        let viewport: CGSize
        let margin: CGFloat
    }

    private struct Prepared: Sendable {
        let layout: AlbumNetworkLayout
        let roots: [Drawing]
    }

    private struct Drawing: Identifiable, Sendable {
        let root: AlbumNetworkLayout.Root
        let path: Path
        var id: Int { root.id }
    }

    private struct Motion {
        var translation: CGSize = .zero
        var magnification: CGFloat = 1
        var anchor: UnitPoint = .center
    }

    var body: some View {
        GeometryReader { geometry in
            let expanded = !focusedPhotos.isEmpty
            let present = Set(graph.photoIDsByPerson.keys)
            let ids = expanded ? Set(selected) : present
            let ordered = expanded ? selected : personOrder.filter(ids.contains) + ids.subtracting(personOrder).sorted()
            let focusByID = Dictionary(uniqueKeysWithValues: focusedPhotos.map { ($0.id, $0) })
            let orderedPrints = photos.compactMap { focusByID[$0.localIdentifier] }
            let request = Request(ids: ordered, photos: orderedPrints, pairCounts: expanded ? [:] : graph.sharedPhotoCounts,
                                  viewport: geometry.size, margin: isInteractive ? 8 : 36)
            let windowOrigin = geometry.frame(in: .global).origin

            ZStack {
                if let prepared, preparedRequest == request {
                    viewport(prepared, size: geometry.size, windowOrigin: windowOrigin)
                        .transition(reduceMotion ? .identity : .opacity)
                } else if expanded {
                    ProgressView().accessibilityLabel("Montando a rede")
                } else {
                    hub
                        .position(x: geometry.size.width / 2, y: 46)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: request) {
                guard request.viewport.width > 0, request.viewport.height > 0 else { return }
                let drawing = await Self.prepare(request)
                guard !Task.isCancelled else { return }
                camera = nil
                withAnimation(expanded && !reduceMotion ? .easeOut(duration: 0.32) : nil) {
                    prepared = drawing
                    preparedRequest = request
                }
            }
        }
    }

    @concurrent
    nonisolated private static func prepare(_ request: Request) async -> Prepared {
        let layout = AlbumNetworkLayout(personIDs: request.ids, sharedPhotos: request.photos,
                                        viewport: request.viewport, margin: request.margin, pairCounts: request.pairCounts)
        let roots = layout.roots.map { root in
            let path = Path { path in
                if let start = root.curves.first?.start { path.move(to: start) }
                for curve in root.curves { path.addCurve(to: curve.end, control1: curve.first, control2: curve.second) }
            }
            return Drawing(root: root, path: path)
        }
        return Prepared(layout: layout, roots: roots)
    }

    @ViewBuilder
    private func viewport(_ prepared: Prepared, size: CGSize, windowOrigin: CGPoint) -> some View {
        let layout = prepared.layout
        let fit = AlbumNetworkCamera.fit(content: layout.size, viewport: size)
        if isInteractive {
            let base = camera ?? fit
            let presented = moving(base, by: motion, content: layout.size, viewport: size)
            let projected = presented.screenPosition(of: layout.center, in: size)
            let anchor = presented.screenPosition(of: layout.hub, in: size)
            let hub = AlbumNetworkHub(position: CGPoint(x: windowOrigin.x + anchor.x, y: windowOrigin.y + anchor.y),
                                      diameter: 63 * presented.scale)
            ZStack {
                Color.clear.contentShape(Rectangle()).accessibilityHidden(true)
                AlbumMetalLayer(graph: lightScene(prepared), camera: presented, isVisible: isVisible)
                network(prepared)
                    .scaleEffect(presented.scale)
                    .position(projected)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .simultaneousGesture(cameraGesture(from: base, content: layout.size, viewport: size))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Rede de pessoas")
            .accessibilityIdentifier("albumNetworkViewport")
            .accessibilityValue(Text(Double(presented.scale), format: .percent.precision(.fractionLength(0))))
            .accessibilityAction(named: Text("Aproximar rede")) {
                camera = base.moved(magnification: 1.5, content: layout.size, viewport: size)
            }
            .accessibilityAction(named: Text("Afastar rede")) {
                camera = base.moved(magnification: 1 / 1.5, content: layout.size, viewport: size)
            }
            .overlay(alignment: .bottomTrailing) {
                if base != fit {
                    Button("Enquadrar rede", systemImage: "arrow.down.right.and.arrow.up.left") { camera = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GlassButtonStyle())
                        .accessibilityIdentifier("albumResetZoom")
                        .padding(4)
                }
            }
            .onChange(of: hub, initial: true) {
                if showsForest, layout.photos.isEmpty { hubChanged?(hub) }
            }
            .onChange(of: locatedPerson, initial: true) {
                guard let node = layout.people.first(where: { $0.id == locatedPerson }) else { return }
                camera = .locate(CGPoint(x: node.portrait.midX, y: node.portrait.midY),
                                 content: layout.size, viewport: size)
            }
        } else {
            network(prepared)
                .scaleEffect(fit.scale)
                .position(fit.screenPosition(of: layout.center, in: size))
                .frame(width: size.width, height: size.height)
                .clipped()
        }
    }

    private func moving(_ camera: AlbumNetworkCamera, by motion: Motion, content: CGSize,
                        viewport: CGSize) -> AlbumNetworkCamera {
        let anchor = CGPoint(x: viewport.width * (motion.anchor.x - 0.5), y: viewport.height * (motion.anchor.y - 0.5))
        return camera.moved(magnification: motion.magnification, anchor: anchor, translation: motion.translation,
                            content: content, viewport: viewport)
    }

    private func cameraGesture(from camera: AlbumNetworkCamera, content: CGSize, viewport: CGSize) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.015)
            .simultaneously(with: DragGesture(minimumDistance: 12))
            .updating($motion) { value, state, _ in state = Self.cameraMotion(value) }
            .onEnded { value in
                self.camera = moving(camera, by: Self.cameraMotion(value), content: content, viewport: viewport)
            }
    }

    private static func cameraMotion(_ value: SimultaneousGesture<MagnifyGesture, DragGesture>.Value) -> Motion {
        if let pinch = value.first { return Motion(magnification: pinch.magnification, anchor: pinch.startAnchor) }
        return Motion(translation: value.second?.translation ?? .zero)
    }

    private func lightScene(_ prepared: Prepared) -> AlbumFlowScene {
        let selection = Set(selected)
        let layout = prepared.layout
        let visibleRoots = prepared.roots.filter { mark in
            isLit(mark.root, by: selection) && !isGrowing(mark.root)
        }
        var nodes: [AlbumFlowScene.Node] = []
        if layout.photos.isEmpty {
            nodes.append(.init(point: layout.hub, radius: 11, isCore: true))
        }
        for node in layout.people where selection.isEmpty || selection.contains(node.id) {
            nodes.append(.init(point: CGPoint(x: node.portrait.midX, y: node.portrait.midY), radius: 13,
                               isSelected: selection.contains(node.id)))
        }
        nodes.append(contentsOf: layout.photos.map {
            .init(point: $0.point, radius: $0.id == layout.featuredPhotoID ? 13 : 9)
        })
        return AlbumFlowScene(nodes: nodes, strands: visibleRoots.map {
            .init(curves: $0.root.curves, width: $0.root.kind == .stem ? min(0.94, 0.44 + Float($0.root.people.count) * 0.035) : 0.52)
        })
    }

    private func isGrowing(_ root: AlbumNetworkLayout.Root) -> Bool {
        guard let growing, isVisible, !reduceMotion else { return false }
        return root.kind == .person(growing)
    }

    private func isLit(_ root: AlbumNetworkLayout.Root, by selection: Set<String>) -> Bool {
        selection.isEmpty || !root.people.isDisjoint(with: selection)
    }

    private func network(_ prepared: Prepared) -> some View {
        let layout = prepared.layout
        let faces = photos.flatMap(\.faces).filter { !$0.isDeleted && $0.person != nil }
        let byPerson = Dictionary(grouping: faces) { $0.person?.id.uuidString ?? "" }
        let byPhoto = Dictionary(photos.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let selection = Set(selected)
        let hasPhotos = !layout.photos.isEmpty

        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                draw(prepared.roots, selection: selection, in: context)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if !hasPhotos { hub.position(layout.hub) }
            if let growing, let branch = prepared.roots.first(where: { isGrowing($0.root) }) {
                GrowingAlbumRoot(path: branch.path)
                    .frame(width: layout.size.width, height: layout.size.height)
                    .id(growing)
            }
            ForEach(layout.people) { node in
                if let face = byPerson[node.id]?.max(by: { $0.width * $0.height < $1.width * $1.height }),
                   let person = face.person {
                    portrait(face, node: node, name: person.isOwner ? String(localized: "Eu") : person.name,
                             active: selection.contains(node.id), dimmed: !selection.isEmpty && !selection.contains(node.id),
                             canSelect: !hasPhotos)
                }
            }
            ForEach(layout.photos) { node in
                if let photo = byPhoto[node.id] {
                    photoButton(photo, node: node).position(node.point)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }

    @ViewBuilder
    private func photoButton(_ photo: Photo, node: AlbumNetworkLayout.PhotoNode) -> some View {
        let button = Button { openPhoto?(node.id) } label: { NetworkPolaroid(photo: photo, side: node.side) }
            .buttonStyle(.plain)
            .accessibilityLabel(PhotoCaption.label(photo.date))
            .accessibilityHint("Abre a polaroid")
            .accessibilityIdentifier("albumPhotoNode")
        if let photoTransition { button.matchedTransitionSource(id: node.id, in: photoTransition) }
        else { button }
    }

    private var hub: some View {
        ZStack {
            if !showsForest {
                Circle().fill(BotanicalStyle.paperShade)
                Image(systemName: "tree.fill").font(.title2).foregroundStyle(BotanicalStyle.ink)
            }
            Circle().strokeBorder(BotanicalStyle.accent.opacity(0.34), lineWidth: 1)
            Circle().strokeBorder(BotanicalStyle.accent.opacity(0.14), lineWidth: 1).padding(4)
        }
        .frame(width: AlbumNetworkLayout.rootSize, height: AlbumNetworkLayout.rootSize)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func portrait(_ face: Face, node: AlbumNetworkLayout.PersonNode, name: String, active: Bool, dimmed: Bool,
                          canSelect: Bool) -> some View {
        let bounds = node.portrait.union(node.label)
        let found = locatedPerson == node.id && canSelect
        let reveals = node.id == growing && canSelect && isVisible && !reduceMotion
        let contents = ZStack(alignment: .topLeading) {
            FaceThumbnail(face: face, side: AlbumNetworkLayout.portraitSize)
                .overlay {
                    if found || active {
                        Circle().strokeBorder(found ? BotanicalStyle.wetInk : BotanicalStyle.accent, lineWidth: 2)
                            .shadow(color: BotanicalStyle.glow.opacity(0.85), radius: 5)
                    }
                }
                .position(x: node.portrait.midX - bounds.minX, y: node.portrait.midY - bounds.minY)
            Text(verbatim: name)
                .font(.caption.weight(active || found ? .bold : .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .foregroundStyle(active ? BotanicalStyle.accent : BotanicalStyle.ink)
                .frame(width: node.label.width, height: node.label.height)
                .position(x: node.label.midX - bounds.minX, y: node.label.midY - bounds.minY)
        }
        .frame(width: bounds.width, height: bounds.height)
        .contentShape(Rectangle())
        .opacity(reveals ? 0 : (dimmed && !found ? 0.49 : 1))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dimmed)
        if isInteractive && canSelect {
            Button { selectPerson?(node.id) } label: { contents }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("albumPerson")
                .contextMenu {
                    if let renamePerson, let person = face.person {
                        Button("Renomear", systemImage: "pencil") { renamePerson(person) }
                    }
                }
                .position(x: bounds.midX, y: bounds.midY)
        } else {
            contents.position(x: bounds.midX, y: bounds.midY)
        }
    }

    private func draw(_ roots: [Drawing], selection: Set<String>, in context: GraphicsContext) {
        var stems = Path(), branches = Path(), dimmed = Path()
        for mark in roots where !isGrowing(mark.root) {
            if !isLit(mark.root, by: selection) { dimmed.addPath(mark.path) }
            else if mark.root.kind == .stem { stems.addPath(mark.path) }
            else { branches.addPath(mark.path) }
        }
        let color = BotanicalStyle.accent
        if !stems.isEmpty { context.strokeGlowing(stems, with: color.opacity(0.48), lineWidth: 2.7, glow: 1.2) }
        if !branches.isEmpty { context.strokeGlowing(branches, with: color.opacity(0.54), lineWidth: 1.35, glow: 1.2) }
        context.stroke(dimmed, with: .color(color.opacity(0.24)),
                       style: .init(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
    }
}

private struct NetworkPolaroid: View {
    let photo: Photo
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(BotanicalStyle.paperShade)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.caption).foregroundStyle(BotanicalStyle.ink)
                }
            }
            .frame(width: side * 0.73, height: side * 0.73)
            .clipShape(.rect(cornerRadius: 2))
            .padding(.horizontal, 3)
            .padding(.top, 3)
            .padding(.bottom, side * 0.14)
            .background(BotanicalStyle.polaroidPaper, in: .rect(cornerRadius: 4))
            .overlay(alignment: .bottom) {
                PolaroidFooter(width: side, date: photo.date)
                    .foregroundStyle(BotanicalStyle.polaroidCaption)
                    .frame(width: side * 0.73, height: side * 0.14)
                    .allowsHitTesting(false)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .task(id: photo.localIdentifier) {
                #if DEBUG
                if photo.localIdentifier.hasPrefix("synthetic-") { return }
                #endif
                for await image in PhotoLibrary.images(for: photo.localIdentifier, size: CGSize(width: 180, height: 180)) {
                    guard !Task.isCancelled else { return }
                    self.image = image
                }
            }
    }
}

private struct GrowingAlbumRoot: View {
    let path: Path
    @State private var progress: CGFloat = 0

    var body: some View {
        path.trim(from: 0, to: progress)
            .stroke(BotanicalStyle.glow, style: .init(lineWidth: 1.8, lineCap: .round))
            .shadow(color: BotanicalStyle.accent.opacity(0.65), radius: 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.75)) { progress = 1 } }
    }
}
#endif
