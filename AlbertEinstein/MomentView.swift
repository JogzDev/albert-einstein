import SwiftUI

/// The photos stay in the Galeria. This plate carries identifiers and in-memory thumbnails only.
struct MomentView: View {
    let moment: TreeMoment
    let dates: [String: Date]
    let people: [String]
    var initialPhotoIndex: Int? = nil
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var photoTransition
    @State private var selectedPhoto: PresentedPhoto?
    @State private var returnPhotoID: String?
    @State private var atTop = true
    @State private var didOpenInitialPhoto = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(moment.date.map(PhotoCaption.day) ?? String(localized: "Sem data"))
                            .font(.title(.largeTitle))
                            .foregroundStyle(.white)
                            .accessibilityAddTraits(.isHeader)
                        if !people.isEmpty {
                            Text("com \(people.formatted(.list(type: .and).locale(Locale(identifier: "pt_BR"))))")
                                .font(.title3)
                                .foregroundStyle(BotanicalStyle.graphite)
                        }
                    }
                    .padding(.top, 20)

                    // A moment of one photo shows it across the plate, not as a lone stamp in the corner.
                    let single = moment.photoIDs.count == 1
                    LazyVGrid(
                        columns: [single ? GridItem(.flexible()) : GridItem(.adaptive(minimum: 145), spacing: 24)],
                        spacing: 32
                    ) {
                        ForEach(moment.photoIDs, id: \.self) { id in
                            MomentThumbnail(id: id, date: dates[id], width: single ? 360 : 180) { image in
                                present(id, thumbnail: image)
                            }
                            .matchedTransitionSource(id: id, in: photoTransition)
                            .accessibilityLabel(PhotoCaption.label(dates[id]))
                            .accessibilityHint("Abre a foto inteira")
                            .id(id)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y <= -geometry.contentInsets.top + 1
            } action: { _, value in atTop = value }
            .simultaneousGesture(
                DragGesture(minimumDistance: 30).onEnded { value in
                    if atTop, value.translation.height > 120,
                       value.translation.height > abs(value.translation.width) * 1.5 {
                        close()
                    }
                }
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Spacer()
                    PhotoCloseButton(action: close)
                }
                .padding(.horizontal, 16)
                .background { BotanicalPaper() }
            }
            .background { BotanicalPaper().ignoresSafeArea() }
            .foregroundStyle(BotanicalStyle.ink)
            .preferredColorScheme(.dark)
            .accessibilityAction(.escape, close)
            .fullScreenCover(item: $selectedPhoto) { photo in
                PhotoPresentation(sourceID: returnPhotoID ?? photo.id, namespace: photoTransition) { dismiss in
                    PhotoViewer(
                        ids: moment.photoIDs, dates: dates, initialID: photo.id,
                        thumbnails: photo.thumbnail.map { [photo.id: $0] } ?? [:],
                        select: { id in
                            // Keep the return source on the plate, including after paging far away.
                            returnPhotoID = id
                            scroll.scrollTo(id, anchor: .center)
                        },
                        close: dismiss
                    )
                }
            }
            .task {
                guard !didOpenInitialPhoto, let index = initialPhotoIndex,
                      moment.photoIDs.indices.contains(index) else { return }
                didOpenInitialPhoto = true
                // Let the first presentation finish before asking UIKit to present another cover.
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                let id = moment.photoIDs[index]
                scroll.scrollTo(id, anchor: .center)
                present(id)
            }
        }
    }

    private func present(_ id: String, thumbnail: UIImage? = nil) {
        returnPhotoID = id
        var transaction = Transaction()
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) { selectedPhoto = PresentedPhoto(id: id, thumbnail: thumbnail) }
    }
}

private struct PresentedPhoto: Identifiable {
    let id: String
    let thumbnail: UIImage?
}

private struct MomentThumbnail: View {
    let id: String
    let date: Date?
    let width: CGFloat
    let present: (UIImage?) -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Button {
            present(image)
        } label: {
            GeometryReader { geometry in
                Polaroid(width: geometry.size.width) {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        PhotoPlaceholder()
                    }
                } strip: {
                    if let date {
                        VStack(spacing: 2) {
                            Text(date, format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "pt_BR")))
                                .font(.caption.weight(.semibold))
                            Text(date, format: .dateTime.hour().minute().locale(Locale(identifier: "pt_BR")))
                                .font(.caption2)
                        }
                    } else {
                        Text("Sem data").font(.caption)
                    }
                }
                .rotationEffect(.degrees(Double(BotanicalSeed.unit(BotanicalSeed.hash(id), 0) * 6 - 3)))
                .shadow(color: BotanicalStyle.glow.opacity(0.25), radius: 10, y: 3)
            }
            .aspectRatio(1 / 1.215, contentMode: .fit)
            .padding(5)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .task(id: id) {
            guard image == nil else { return }
            for await image in PhotoLibrary.images(
                for: id, size: CGSize(width: width * displayScale, height: width * 1.25 * displayScale)
            ) {
                guard !Task.isCancelled else { return }
                self.image = image
            }
        }
        // Lazy grids can preserve cell state after disappearance, so release pixels explicitly.
        .onDisappear { image = nil }
    }
}

struct PhotoPlaceholder: View {
    var body: some View {
        Rectangle()
            .fill(BotanicalStyle.paperShade)
            .overlay {
                Image(systemName: "photo")
                    .font(.system(size: 24, weight: .ultraLight))
                    .foregroundStyle(BotanicalStyle.graphite)
            }
            .accessibilityLabel("Foto indisponível")
    }
}

nonisolated enum PhotoCaption {
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "pt_BR")))
    }

    /// Curta, para a tarja da polaroid: "27 nov. 2026".
    static func short(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    static func label(_ date: Date?) -> String {
        guard let date else { return String(localized: "Foto sem data") }
        let time = date.formatted(.dateTime.hour().minute().locale(Locale(identifier: "pt_BR")))
        return String(localized: "Foto de \(day(date)), às \(time)")
    }
}

struct PhotoCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .frame(width: 20, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassButtonStyle())
        .accessibilityLabel("Fechar")
    }
}

/// Both covers share the system zoom. Reduced Motion uses an opacity-only presentation.
struct PhotoPresentation<Content: View>: View {
    let sourceID: String
    let namespace: Namespace.ID
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var visible = false
    @State private var closing = false

    var body: some View {
        Group {
            if reduceMotion {
                surface
            } else {
                surface.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
            }
        }
        .presentationBackground(.clear)
        .task {
            withAnimation(.easeInOut(duration: 0.18)) { visible = true }
        }
    }

    private var surface: some View {
        content(close)
            .opacity(reduceMotion && !visible ? 0 : 1)
    }

    private func close() {
        guard !closing else { return }
        closing = true
        if reduceMotion {
            Task { @MainActor in
                withAnimation(.easeInOut(duration: 0.18)) { visible = false }
                try? await Task.sleep(for: .milliseconds(180))
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { dismiss() }
            }
        } else {
            dismiss()
        }
    }
}

#Preview("Momento · fotos indisponíveis") {
    MomentView(
        moment: TreeMoment(id: "preview", date: .now, photoIDs: ["example-1", "example-2", "example-3"], personIDs: []),
        dates: ["example-1": .now, "example-2": .now], people: ["Ana", "Bia"], close: {}
    )
}
