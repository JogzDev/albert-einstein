import SwiftUI

import SwiftData

struct PolaroidGrassBackdrop: View {
    var body: some View {
        Image(uiImage: ForestCoordinator.grassTexture)
            .resizable(resizingMode: .tile)
            .overlay {
                RadialGradient(colors: [.clear, .black.opacity(0.62)], center: .center,
                               startRadius: 90, endRadius: 550)
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.62), .clear, .clear, .black.opacity(0.56)],
                               startPoint: .top, endPoint: .bottom)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct AlbumPolaroidGrid: View {
    let photos: [Photo]
    let namespace: Namespace.ID
    /// Escolhendo fotos: as marcadas (nil fora desse modo).
    var chosen: Set<String>? = nil
    let open: (Photo) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(photos, id: \.localIdentifier) { photo in
                Button {
                    open(photo)
                } label: {
                    Color.clear
                        .aspectRatio(1 / 1.215, contentMode: .fit)
                        .overlay {
                            GeometryReader { geometry in
                                Polaroid(width: geometry.size.width, glossy: true, date: photo.date,
                                         text: PolaroidNote(data: photo.polaroidNote).text) {
                                    FramedPhoto(id: photo.localIdentifier, faces: photo.faces.filter { !$0.isDeleted }.map(\.box))
                                }
                            }
                        }
                        .shadow(color: .black.opacity(0.48), radius: 7, y: 4)
                        .opacity(chosen.map { $0.contains(photo.localIdentifier) ? 1 : 0.6 } ?? 1)
                        .overlay(alignment: .topTrailing) {
                            if let chosen {
                                let on = chosen.contains(photo.localIdentifier)
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(on ? Color.black : .white, on ? BotanicalStyle.sage : .black.opacity(0.35))
                                    .padding(6)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PhotoCaption.label(photo.date))
                .accessibilityAddTraits(chosen?.contains(photo.localIdentifier) == true ? .isSelected : [])
                .matchedTransitionSource(id: photo.localIdentifier, in: namespace)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fotos da rede")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: photos.map(\.localIdentifier))
    }

    private var columns: [GridItem] {
        let count = max(1, min(photos.count, dynamicType.isAccessibilitySize ? 2 : 3))
        return Array(repeating: GridItem(.flexible(minimum: 44, maximum: 148), spacing: 10), count: count)
    }
}
