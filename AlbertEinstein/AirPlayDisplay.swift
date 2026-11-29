#if DEBUG
import SwiftData
import SwiftUI

/// The external scene has its own layout and no controls.
struct AirPlayDisplay: View {
    let presentation: AirPlayPresentation
    @State private var displayID = UUID()
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black
            if presentation.isPlaying {
                GeometryReader { geometry in screen(in: geometry) }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .preferredColorScheme(.dark)
        .onAppear { presentation.attach(displayID) }
        .onDisappear { presentation.detach(displayID) }
    }

    private func screen(in geometry: GeometryProxy) -> some View {
        let size = geometry.size
        return ZStack {
            if let tree = presentation.tree {
                treeStage(tree, size: size)
            } else {
                ForestSceneView(
                    trees: presentation.trees.enumerated().map { ForestTreeInfo(tree: $0.element, index: $0.offset) },
                    selectedID: nil, drop: nil, nightID: nil, hubInWindow: .zero, isInFocus: false,
                    animates: phase != .background, onSelect: { _ in }, onOpenPhoto: { _ in }
                )
            }
            if let photo = presentation.photoOnTV {
                PolaroidGrassBackdrop()
                AirPlayPolaroid(
                    photo: photo, viewport: CGSize(width: size.width * 0.86, height: max(1, size.height * 0.90 - 90)),
                    isFullSize: true
                )
                .id(photo.localIdentifier)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: presentation.isPhotoOpen)
    }

    private func treeStage(_ tree: Tree, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: size.height * 0.025) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tree.name)
                    .font(.system(size: max(22, size.height * 0.042), weight: .bold, design: .rounded))
                    .lineLimit(1)
                if !presentation.selectedPeople.isEmpty {
                    Text(presentation.selectedPeople.map(\.name).joined(separator: " + "))
                        .font(.system(size: max(17, size.height * 0.027), weight: .semibold))
                        .foregroundStyle(BotanicalStyle.accent)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(BotanicalStyle.ink)

            HStack(spacing: size.width * 0.025) {
                GeometryReader { panel in
                    let frame = panel.size
                    let scale = max(1, min(frame.width / 560, frame.height / 420))
                    FusionNetworkPreview(
                        photos: presentation.photos, personOrder: presentation.people.map { $0.id.uuidString },
                        graph: presentation.graph, growing: nil, selected: presentation.selection,
                        isVisible: !presentation.isPhotoOpen, isInteractive: false,
                        focusedPhotos: presentation.focusedPhotos
                    )
                    .frame(width: frame.width / scale, height: frame.height / scale)
                    .scaleEffect(scale)
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                }
                if let index = presentation.fanIndex {
                    fan(presentation.visiblePhotos, at: index)
                        .background { PolaroidGrassBackdrop().clipShape(.rect(cornerRadius: 28)) }
                }
            }
        }
        .padding(.horizontal, size.width * 0.055)
        .padding(.vertical, size.height * 0.07)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { BotanicalPaper() }
    }

    private func fan(_ photos: [Photo], at index: Int) -> some View {
        GeometryReader { geometry in
            let first = max(0, index - 1)
            let end = min(photos.count, index + 2)
            let cards = photos[first..<end]
            let side = min(geometry.size.width * 0.56, geometry.size.height * 0.54)
            ZStack {
                ForEach(cards, id: \.localIdentifier) { photo in
                    let offset = (cards.firstIndex(of: photo) ?? index) - index
                    AirPlayPolaroid(photo: photo, viewport: CGSize(width: side, height: side), isFullSize: false)
                        .rotationEffect(.degrees(Double(offset) * 12))
                        .scaleEffect(offset == 0 ? 1 : 0.91)
                        .offset(x: CGFloat(offset) * side * 0.36, y: offset == 0 ? 0 : side * 0.08)
                        .zIndex(offset == 0 ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct AirPlayPolaroid: View {
    let photo: Photo
    let viewport: CGSize
    let isFullSize: Bool
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        let scale = min(displayScale, 3840 / max(1, viewport.width, viewport.height))
        let request = CGSize(width: viewport.width * scale, height: viewport.height * scale)
        Polaroid(width: isFullSize ? min(viewport.width, viewport.height / 1.215) : viewport.width,
                 toned: false, date: photo.date, text: PolaroidNote(data: photo.polaroidNote).text) {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                PhotoPlaceholder()
            }
        }
        .shadow(color: .black.opacity(0.48), radius: 12, y: 6)
        .task(id: request) {
            for await image in PhotoLibrary.images(for: photo.localIdentifier, size: request) {
                guard !Task.isCancelled else { return }
                let print = await PolaroidFilter.print(image, id: photo.localIdentifier,
                                                       faces: photo.faces.filter { !$0.isDeleted }.map(\.box))
                guard !Task.isCancelled else { return }
                self.image = print
            }
        }
    }
}
#endif
