import SwiftUI

/// Matte instant-photo paper. The static frame stays cheap while the roots scroll.
struct Polaroid<Photo: View, Strip: View>: View {
    let width: CGFloat
    var glossy = false
    /// O reflexo do plástico (verniz e brilho no alto da foto). Fica de fora na polaroid exportada.
    var reflects = true
    /// Desloca o reflexo, em larguras do cartão (inclinar a foto faz a luz correr).
    var shine: CGFloat = 0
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
            if glossy { paperShade }
            window.offset(x: bezel, y: bezel)
            strip
                .foregroundStyle(BotanicalStyle.polaroidCaption)
                .frame(width: photoSide, height: stripHeight * 0.86)
                .offset(x: bezel, y: bezel + photoSide + stripHeight * 0.06)
        }
        .frame(width: width, height: height)
        // o verniz passa por cima da foto também, como numa polaroid de verdade
        .overlay { if glossy && reflects { glare } }
        .clipShape(shape)
        .overlay(shape.strokeBorder(edgeLight, lineWidth: max(width * (glossy ? 0.007 : 0.004), 0.5)))
    }

    /// O papel não é uma chapa branca: clareia de um canto e escurece de leve no outro.
    private var paperShade: some View {
        LinearGradient(stops: [.init(color: .white.opacity(0.7), location: 0),
                               .init(color: .clear, location: 0.42),
                               .init(color: .black.opacity(0.09), location: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Quina iluminada em cima e sombreada embaixo, para o cartão ter espessura.
    private var edgeLight: LinearGradient {
        LinearGradient(colors: glossy ? [.white.opacity(0.95), .black.opacity(0.22)] : [.black.opacity(0.08)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// O verniz: uma faixa larga e outra fina de luz atravessando o cartão em diagonal.
    /// Só degradês simples, para dezenas de polaroids na rede não pesarem.
    private var glare: some View {
        ZStack {
            band(width: width * 0.52, strength: 0.27)
                .offset(x: width * (-0.12 + shine))
            band(width: width * 0.13, strength: 0.22)
                .offset(x: width * (0.28 + shine * 1.25))
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func band(width bandWidth: CGFloat, strength: Double) -> some View {
        LinearGradient(colors: [.white.opacity(0), .white.opacity(strength), .white.opacity(0)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: bandWidth, height: height * 1.8)
            .rotationEffect(.degrees(28))
    }

    private var window: some View {
        let edge = RoundedRectangle(cornerRadius: corner * 0.35, style: .continuous)
        return photo
            // sem a cópia filtrada, um retoque leve ao vivo
            .saturation(glossy ? 1 : 0.9)
            .contrast(glossy ? 1 : 0.95)
            .frame(width: photoSide, height: photoSide)
            .clipShape(edge)
            .overlay {
                if glossy {
                    // a foto fica um pouco funda no papel, com o reflexo do plástico no alto
                    ZStack {
                        LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top,
                                       endPoint: UnitPoint(x: 0.5, y: 0.05))
                        if reflects {
                            RadialGradient(colors: [.white.opacity(0.2), .clear], center: UnitPoint(x: 0.18, y: 0.1),
                                           startRadius: 0, endRadius: photoSide * 0.75)
                        }
                    }
                    .clipShape(edge)
                    .allowsHitTesting(false)
                }
            }
            .overlay(edge.strokeBorder(.black.opacity(0.18), lineWidth: max(width * 0.004, 0.5)))
    }
}

extension Polaroid where Strip == EmptyView {
    init(width: CGFloat, glossy: Bool = false, @ViewBuilder photo: () -> Photo) {
        self.init(width: width, glossy: glossy, photo: photo, strip: { EmptyView() })
    }
}

extension Polaroid where Strip == PolaroidFooter {
    init(width: CGFloat, glossy: Bool = false, reflects: Bool = true, date: Date?, text: String = "",
         @ViewBuilder photo: () -> Photo) {
        self.init(width: width, glossy: glossy, reflects: reflects, photo: photo) {
            PolaroidFooter(width: width, date: date, text: text)
        }
    }
}

/// A tarja de baixo: a data no meio dela (e o texto escrito, se houver).
struct PolaroidFooter: View {
    let width: CGFloat
    let date: Date?
    var text = ""

    var body: some View {
        let large = width >= 180
        VStack(spacing: large ? 2 : 0) {
            if !text.isEmpty {
                Text(verbatim: text)
                    .lineLimit(large ? 2 : 1)
                    .accessibilityIdentifier("polaroidSavedText")
            }
            if let caption {
                Text(verbatim: caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: large ? max(11, width * 0.052) : min(16, max(5, width * 0.083)),
                      weight: .medium, design: .rounded))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal, min(5, width * 0.025))
    }

    private var caption: String? {
        guard let date else { return nil }
        if width >= 180 { return PhotoCaption.short(date) }
        return date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).locale(Locale(identifier: "pt_BR")))
    }
}
