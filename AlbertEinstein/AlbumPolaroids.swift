import SwiftUI

/// Instant-photo paper with a wider caption strip. The larger print can tilt from the strip.
struct AlbumPolaroidFrame<Content: View>: View {
    let caption: String?
    var interactive = false
    var photoSize: CGSize?
    var noteData: Data?
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt: CGSize = .zero

    var body: some View {
        let border: CGFloat = interactive ? 9 : 5
        let shape = RoundedRectangle(cornerRadius: interactive ? 8 : 5)
        let note = PolaroidNote(data: noteData)
        let footer = margin(note).frame(height: interactive ? 78 : 32, alignment: .bottom)
        VStack(alignment: .leading, spacing: 0) {
            content()
                .frame(width: photoSize?.width, height: photoSize?.height)
                .clipShape(.rect(cornerRadius: 2))
            if interactive {
                footer
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard !reduceMotion else { return }
                            tilt = CGSize(width: max(-1, min(1, value.translation.width / 85)),
                                          height: max(-1, min(1, value.translation.height / 65)))
                        }
                        .onEnded { _ in withAnimation(.easeOut(duration: 0.26)) { tilt = .zero } })
            } else {
                footer
            }
        }
        .padding([.top, .horizontal], border)
        .frame(width: photoSize.map { $0.width + 2 * border })
        .background(BotanicalStyle.polaroidPaper, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .rotation3DEffect(.degrees(Double(tilt.width) * 13), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(Double(-tilt.height) * 10), axis: (x: 1, y: 0, z: 0))
        .shadow(color: .black.opacity(0.48), radius: interactive ? 20 : 7, y: interactive ? 12 : 4)
    }

    private func margin(_ note: PolaroidNote) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !note.text.isEmpty {
                Text(verbatim: note.text)
                    .lineLimit(interactive ? 2 : 1)
                    .accessibilityIdentifier("polaroidSavedText")
            }
            if !note.strokes.isEmpty {
                PolaroidInk(strokes: note.strokes)
                    .stroke(BotanicalStyle.polaroidCaption,
                            style: .init(lineWidth: interactive ? 1.8 : 1.1, lineCap: .round, lineJoin: .round))
                    .frame(height: interactive ? (note.text.isEmpty ? 56 : 30) : 12)
                    .accessibilityLabel("Escrita à mão")
            }
            if note.isEmpty, let caption {
                Text(caption).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .font((interactive ? Font.footnote : .caption2).weight(.medium))
        .foregroundStyle(BotanicalStyle.polaroidCaption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 3)
        .padding(.bottom, interactive ? 11 : 4)
        .accessibilityHidden(note.isEmpty)
    }
}

#if DEBUG
struct PolaroidGrassBackdrop: View {
    private static let grass = ForestCoordinator.grassTexture()

    var body: some View {
        Image(uiImage: Self.grass)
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
                                Polaroid(width: geometry.size.width, toned: false) {
                                    FramedPhoto(id: photo.localIdentifier, faces: photo.faces.map(\.box))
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
#endif
