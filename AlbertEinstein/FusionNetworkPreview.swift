#if DEBUG
import RedeKit
import SwiftData
import SwiftUI

struct FusionNetworkPreview: View {
    let photos: [Photo]
    let personOrder: [String]
    let graph: AlbumGraph
    let growing: String?
    @Binding var selected: [String]
    let isVisible: Bool
    var showsForest = false
    var isInteractive = true
    var showsConnections = false
    var openPhoto: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layout: AlbumNetworkLayout?
    @State private var preparedRequest: Request?

    private struct Request: Equatable, Sendable {
        let ids: [String]
        let shared: [AlbumGraph.Photo]
        let viewport: CGSize
        let margin: CGFloat
    }

    var body: some View {
        GeometryReader { geometry in
            let shared = showsConnections ? graph.sharedPhotos(containingAll: selected) : []
            let ids = shared.isEmpty ? graph.nodeIDs : Set(shared.flatMap(\.personIDs))
            let ordered = personOrder.filter(ids.contains) + ids.subtracting(personOrder).sorted()
            let request = Request(ids: ordered, shared: shared, viewport: geometry.size, margin: isInteractive ? 8 : 36)

            ZStack {
                Color.clear.allowsHitTesting(false)
                if let layout, preparedRequest == request {
                    viewport(layout, available: geometry.size)
                } else if shared.isEmpty {
                    hub
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: request) {
                let prepared = await Self.prepare(request)
                guard !Task.isCancelled else { return }
                layout = prepared
                preparedRequest = request
            }
        }
    }

    @concurrent
    nonisolated private static func prepare(_ request: Request) async -> AlbumNetworkLayout {
        AlbumNetworkLayout(personIDs: request.ids, sharedPhotos: request.shared, viewport: request.viewport,
                           margin: request.margin)
    }

    @ViewBuilder
    private func viewport(_ layout: AlbumNetworkLayout, available: CGSize) -> some View {
        if layout.size.width <= available.width, layout.size.height <= available.height {
            network(layout)
        } else if isInteractive {
            ScrollView([.horizontal, .vertical]) { network(layout) }
                .defaultScrollAnchor(.center, for: .initialOffset)
                .scrollBounceBehavior(.basedOnSize)
        } else {
            let scale = min(available.width / layout.size.width, available.height / layout.size.height)
            network(layout)
                .scaleEffect(scale)
                .frame(width: available.width, height: available.height)
        }
    }

    private func network(_ layout: AlbumNetworkLayout) -> some View {
        let faces = photos.flatMap(\.faces).filter { !$0.isDeleted && $0.person != nil }
        let byPerson = Dictionary(grouping: faces) { $0.person?.id.uuidString ?? "" }
        let byPhoto = Dictionary(photos.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let selection = Set(selected)
        let hasPhotos = !layout.photos.isEmpty
        let reveal = isVisible && !reduceMotion ? growing : nil
        let growingRoot = reveal.flatMap { id in layout.roots.first { $0.kind == .person(id) } }

        return ZStack(alignment: .topLeading) {
            if isInteractive {
                Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { selected = [] }
                    .accessibilityHidden(true)
            }
            Canvas { context, _ in
                for root in layout.roots where root.id != growingRoot?.id {
                    let active = selection.isEmpty || !root.people.isDisjoint(with: selection)
                    draw(root, active: active, expanded: hasPhotos, in: context)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if let growingRoot, let reveal {
                GrowingAlbumRoot(points: growingRoot.points)
                    .frame(width: layout.size.width, height: layout.size.height)
                    .id(reveal)
            }
            if !hasPhotos { hub.position(layout.center) }
            ForEach(layout.people) { node in
                if let face = byPerson[node.id]?.max(by: { $0.width * $0.height < $1.width * $1.height }),
                   let person = face.person {
                    let displayName = person.isOwner ? String(localized: "Eu") : person.name
                    let active = selection.contains(node.id)
                    let opacity = node.id == reveal && !hasPhotos ? 0.0 : (hasPhotos || selection.isEmpty || active ? 1.0 : 0.48)
                    portrait(face, id: node.id, name: displayName, active: active, opacity: opacity)
                        .position(x: node.portrait.midX, y: node.portrait.midY)
                    Text(verbatim: displayName)
                        .font(.caption.weight(active ? .bold : .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundStyle(active ? BotanicalStyle.accent : BotanicalStyle.ink)
                        .padding(.horizontal, 3)
                        .frame(width: node.label.width, height: node.label.height)
                        .position(x: node.label.midX, y: node.label.midY)
                        .opacity(opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            ForEach(layout.photos) { node in
                if let photo = byPhoto[node.id] {
                    Button { openPhoto?(node.id) } label: { SharedPhotoNode(photo: photo) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(PhotoCaption.label(photo.date))
                        .accessibilityHint("Abre a foto em comum")
                        .accessibilityIdentifier("albumSharedPhoto")
                        .position(node.point)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }

    @ViewBuilder
    private var hub: some View {
        let disc = ZStack {
            if !showsForest {
                Circle().fill(BotanicalStyle.paperShade)
                Image(systemName: "tree.fill").font(.title2).foregroundStyle(BotanicalStyle.ink)
            }
            Circle().strokeBorder(BotanicalStyle.accent.opacity(0.34), lineWidth: 1)
            Circle().strokeBorder(BotanicalStyle.accent.opacity(0.14), lineWidth: 1).padding(4)
        }
        .frame(width: AlbumNetworkLayout.rootSize, height: AlbumNetworkLayout.rootSize)
        .contentShape(.circle)
        if isInteractive {
            Button { selected = [] } label: { disc }
                .buttonStyle(.plain)
                .accessibilityLabel("Todas as fotos")
        } else {
            disc
        }
    }

    @ViewBuilder
    private func portrait(_ face: Face, id: String, name: String, active: Bool, opacity: Double) -> some View {
        let avatar = FaceThumbnail(face: face, side: AlbumNetworkLayout.portraitSize)
            .overlay {
                if active {
                    Circle().strokeBorder(BotanicalStyle.accent, lineWidth: 2)
                        .shadow(color: BotanicalStyle.accent.opacity(0.48), radius: 5)
                }
            }
            .opacity(opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: opacity)
            .contentShape(Rectangle())
        if isInteractive {
            Button {
                if selected.contains(id) { selected.removeAll { $0 == id } }
                else { selected.append(id) }
            } label: {
                avatar
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("albumPerson")
        } else {
            avatar
        }
    }

    private func draw(_ root: AlbumNetworkLayout.Root, active: Bool, expanded: Bool, in context: GraphicsContext) {
        let path = albumRootPath(root.points)
        let width = root.kind == .stem ? 3.3 : (expanded ? 1.2 : 1.65)
        let color = expanded ? BotanicalStyle.glow : BotanicalStyle.accent
        context.stroke(path, with: .color(color.opacity(active ? 0.10 : 0.025)),
                       style: StrokeStyle(lineWidth: width + 5.0, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(color.opacity(active ? 0.58 : (expanded ? 0.34 : 0.22))),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        if root.kind == .stem {
            context.stroke(path, with: .color(BotanicalStyle.glow.opacity(active ? 0.42 : 0.16)),
                           style: StrokeStyle(lineWidth: 0.6, lineCap: .round))
        }
    }
}

private func albumRootPath(_ points: [CGPoint]) -> Path {
    Path { path in
        guard let first = points.first, let end = points.last else { return }
        path.move(to: first)
        for index in points.indices.dropFirst().dropLast() {
            let corner = points[index]
            func toward(_ point: CGPoint) -> CGPoint {
                let dx = point.x - corner.x, dy = point.y - corner.y
                let weight = min(0.32, 3.3 / max(1, hypot(dx, dy)))
                return CGPoint(x: corner.x + dx * weight, y: corner.y + dy * weight)
            }
            path.addLine(to: toward(points[index - 1]))
            path.addQuadCurve(to: toward(points[index + 1]), control: corner)
        }
        path.addLine(to: end)
    }
}

private struct SharedPhotoNode: View {
    let photo: Photo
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
            .frame(width: 28, height: 28)
            .clipShape(.rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(BotanicalStyle.glow, lineWidth: 1))
            .padding(8)
            .contentShape(Rectangle())
            .task(id: photo.localIdentifier) {
                #if DEBUG
                if photo.localIdentifier.hasPrefix("synthetic-") { return }
                #endif
                for await image in PhotoLibrary.images(for: photo.localIdentifier, size: CGSize(width: 64, height: 64)) {
                    guard !Task.isCancelled else { return }
                    self.image = image
                }
            }
    }
}

private struct GrowingAlbumRoot: View {
    let points: [CGPoint]
    @State private var progress: CGFloat = 0

    var body: some View {
        albumRootPath(points).trim(from: 0, to: progress)
            .stroke(BotanicalStyle.glow, style: .init(lineWidth: 1.8, lineCap: .round))
            .shadow(color: BotanicalStyle.accent.opacity(0.65), radius: 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { withAnimation(.easeOut(duration: 0.75)) { progress = 1 } }
    }
}
#endif
