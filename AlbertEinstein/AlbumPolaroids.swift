import SwiftUI

/// The metal stays still on the fan. The larger card responds to a drag across its margin.
struct AlbumPolaroidFrame<Content: View>: View {
    let caption: String?
    var interactive = false
    var photoSize: CGSize?
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt: CGSize = .zero

    var body: some View {
        let border: CGFloat = interactive ? 9 : 5
        VStack(alignment: .leading, spacing: 0) {
            content()
                .frame(width: photoSize?.width, height: photoSize?.height)
                .clipShape(.rect(cornerRadius: 2))
            if interactive {
                margin
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard !reduceMotion else { return }
                            tilt = CGSize(width: max(-1, min(1, value.translation.width / 85)),
                                          height: max(-1, min(1, value.translation.height / 65)))
                        }
                        .onEnded { _ in withAnimation(.easeOut(duration: 0.26)) { tilt = .zero } })
            } else {
                margin.frame(height: 24)
            }
        }
        .padding([.top, .horizontal], border)
        .frame(width: photoSize.map { $0.width + 2 * border })
        .background { surface }
        .clipShape(.rect(cornerRadius: interactive ? 8 : 5))
        .overlay {
            RoundedRectangle(cornerRadius: interactive ? 8 : 5)
                .strokeBorder(.white.opacity(0.28), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .rotation3DEffect(.degrees(Double(tilt.width) * 13), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(Double(-tilt.height) * 10), axis: (x: 1, y: 0, z: 0))
        .shadow(color: .black.opacity(0.48), radius: interactive ? 20 : 7, y: interactive ? 12 : 4)
    }

    private var margin: some View {
        HStack {
            if let caption {
                Text(caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .font((interactive ? Font.footnote : .caption2).weight(.semibold))
        .foregroundStyle(Color(hex: 0x17251C))
        .padding(.horizontal, 2)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var surface: some View {
        if interactive {
            GeometryReader { geometry in
                Rectangle()
                    .fill(Color(hex: 0xACB7AF))
                    .colorEffect(ShaderLibrary.metalFoil(
                        .float2(Float(geometry.size.width), Float(geometry.size.height)),
                        .float2(Float(tilt.width), Float(tilt.height))
                    ))
            }
        } else {
            LinearGradient(
                colors: [Color(hex: 0x8B9B90), Color(hex: 0xD7E1D8), Color(hex: 0xAAB8AD), Color(hex: 0xCAD6CC)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }
}

#if DEBUG
struct AlbumPolaroidFan: View {
    let photos: [Photo]
    let selection: [String]
    let namespace: Namespace.ID
    let open: (Photo) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var revealing = false

    var body: some View {
        GeometryReader { geometry in
            let arcSize = fanSize
            let spacing: CGFloat = 7
            let room = geometry.size.width - 32 - CGFloat(arcSize - 1) * spacing
            let width = max(44, min(150, room / CGFloat(arcSize)))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .center, spacing: spacing) {
                    ForEach(Array(photos.enumerated()), id: \.element.localIdentifier) { index, photo in
                        let turn = arcSize == 1 ? 0 : 2 * Double(index % arcSize) / Double(arcSize - 1) - 1
                        Button {
                            open(photo)
                        } label: {
                            AlbumPolaroidFrame(caption: photo.date?.formatted(
                                .dateTime.day().month(.abbreviated).locale(Locale(identifier: "pt_BR"))
                            )) {
                                AssetThumbnail(localIdentifier: photo.localIdentifier, specimen: true)
                            }
                            .frame(width: width)
                            .rotationEffect(.degrees(dynamicType.isAccessibilitySize ? 0 : turn * 8))
                            .offset(y: cardOffset(turn, firstArc: index < arcSize))
                            .opacity(revealing && index < arcSize ? 0.35 : 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(PhotoCaption.label(photo.date))
                        .matchedTransitionSource(id: photo.localIdentifier, in: namespace)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .id(selection)
        }
        .frame(height: dynamicType.isAccessibilitySize ? 213 : 184)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fotos da rede")
        .task(id: selection) {
            guard !reduceMotion else { return }
            revealing = true
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.39, bounce: 0.12)) { revealing = false }
        }
    }

    private var fanSize: Int {
        if dynamicType.isAccessibilitySize { return max(1, min(photos.count, 2)) }
        return photos.count == 4 ? 4 : max(1, min(photos.count, 3))
    }

    private func cardOffset(_ turn: Double, firstArc: Bool) -> CGFloat {
        let resting = dynamicType.isAccessibilitySize ? 0 : abs(turn) * 7
        return resting + (revealing && firstArc ? -22 : 0)
    }
}
#endif
