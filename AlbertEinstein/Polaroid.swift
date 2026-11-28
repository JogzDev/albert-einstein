import SwiftUI

/// Matte instant-photo paper. The static frame stays cheap while the roots scroll.
struct Polaroid<Photo: View, Strip: View>: View {
    let width: CGFloat
    @ViewBuilder var photo: Photo
    @ViewBuilder var strip: Strip

    var bezel: CGFloat { width * 0.055 }
    var photoSide: CGFloat { width - bezel * 2 }
    var stripHeight: CGFloat { width * 0.27 }
    var height: CGFloat { bezel + photoSide + stripHeight }
    var corner: CGFloat { width * 0.045 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.fill(BotanicalStyle.polaroidPaper)
            window.offset(x: bezel, y: bezel)
            strip
                .foregroundStyle(BotanicalStyle.polaroidCaption)
                .frame(width: photoSide, height: stripHeight * 0.86)
                .offset(x: bezel, y: bezel + photoSide + stripHeight * 0.06)
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: max(width * 0.004, 0.5)))
    }

    private var window: some View {
        let edge = RoundedRectangle(cornerRadius: corner * 0.35, style: .continuous)
        return photo
            .saturation(0.9)
            .contrast(0.95)
            .frame(width: photoSide, height: photoSide)
            .clipShape(edge)
            .overlay(edge.strokeBorder(.black.opacity(0.18), lineWidth: max(width * 0.004, 0.5)))
    }
}

extension Polaroid where Strip == EmptyView {
    init(width: CGFloat, @ViewBuilder photo: () -> Photo) {
        self.init(width: width, photo: photo, strip: { EmptyView() })
    }
}

#Preview {
    Polaroid(width: 180) {
        LinearGradient(colors: [.orange, .purple], startPoint: .top, endPoint: .bottom)
    } strip: {
        Text("13 de nov.").font(.system(.caption, design: .rounded).weight(.medium))
    }
    .rotationEffect(.degrees(-4))
    .shadow(color: BotanicalStyle.glow.opacity(0.85), radius: 15)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}
