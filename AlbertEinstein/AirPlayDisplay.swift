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
        let region = geometry.frame(in: .global)
        let networkWidth = presentation.fanIndex == nil ? size.width : size.width * 0.53
        let networkScale = max(1, size.height / 460)
        let hub = CGPoint(x: region.minX + networkWidth / 2, y: region.midY)
        let tree = presentation.tree
        return ZStack {
            ForestSceneView(
                trees: presentation.trees.enumerated().map { ForestTreeInfo(tree: $0.element, index: $0.offset) },
                selectedID: tree?.persistentModelID, drop: nil, nightID: tree?.persistentModelID,
                hubInWindow: hub, hubDiameter: 63 * networkScale, isInFocus: presentation.person != nil,
                animates: phase != .background && !presentation.isPhotoOpen,
                onSelect: { _ in }, onOpenPhoto: { _ in }
            )
            if let tree {
                HStack(spacing: 0) {
                    FusionNetworkPreview(
                        photos: presentation.photos, personOrder: presentation.people.map { $0.id.uuidString },
                        graph: presentation.graph, growing: nil, selected: .constant(presentation.selection),
                        isVisible: !presentation.isPhotoOpen, showsForest: true, isInteractive: false
                    )
                    .frame(width: networkWidth / networkScale, height: size.height / networkScale)
                    .scaleEffect(networkScale)
                    .frame(width: networkWidth, height: size.height)
                    if let index = presentation.fanIndex {
                        fan(presentation.visiblePhotos, at: index)
                            .padding(.trailing, size.width * 0.045)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(tree.name)
                        .font(.system(size: max(22, size.height * 0.042), weight: .bold, design: .rounded))
                    if let person = presentation.person {
                        Text([person, presentation.companion].compactMap { $0?.name }.joined(separator: " + "))
                            .font(.system(size: max(17, size.height * 0.027), weight: .semibold))
                            .foregroundStyle(BotanicalStyle.accent)
                    }
                }
                .foregroundStyle(BotanicalStyle.ink)
                .padding(.horizontal, size.width * 0.055)
                .padding(.vertical, size.height * 0.07)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if let photo = presentation.photoOnTV {
                Color.black
                AirPlayPolaroid(
                    photo: photo, viewport: CGSize(width: size.width * 0.86, height: size.height * 0.83),
                    isFullSize: true
                )
                .id(photo.localIdentifier)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: presentation.isPhotoOpen)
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
        let size = isFullSize
            ? PhotoFit.rect(imageSize: image?.size ?? CGSize(width: 1, height: 1), viewport: viewport).size
            : viewport
        AlbumPolaroidFrame(caption: photo.date.map(PhotoCaption.day), interactive: isFullSize, photoSize: size) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: isFullSize ? .fit : .fill)
            } else {
                PhotoPlaceholder()
            }
        }
        .task(id: request) {
            for await image in PhotoLibrary.images(for: photo.localIdentifier, size: request) {
                guard !Task.isCancelled else { return }
                self.image = image
            }
        }
    }
}
#endif
