#if DEBUG
import SwiftUI

/// Peças visuais do Elo usadas pela rede.
enum Elo {
    // Cores
    static let leaf   = Color(hex: 0xA9C79A)   // verde folha (sálvia): destaque de ações
    static let thread = Color(hex: 0xC6F0A4)   // verde-luz: o que está conectado
    static let gold   = Color(hex: 0xC6F0A4)
    static let earth  = Color(hex: 0x3B2A20)
    static let cream  = Color(hex: 0xFBF3E2)
    static let night  = Color(hex: 0x0B1420)
    static let panel = Color(hex: 0x19251F)
    static let mist   = Color(hex: 0x4A6E6A)
    // Verdes naturais dos botões (no lugar do verde-limão neon, que deixava tudo com cara de tecnologia)
    static let sage      = Color(hex: 0xA9C79A)   // sálvia: o que está ativo / selecionado
    static let sageLight = Color(hex: 0xC9DAB6)   // sálvia clara: topo das pílulas
    static let moss      = Color(hex: 0x1F2B21)   // musgo: texto em cima da sálvia
    static let forest    = Color(hex: 0x46704F)   // verde-mata: vidro dos botões

    // Voz
    static let name = "Elo"
    static let tagline = "Suas memórias, nossas raízes."

    // Tipografia: arredondada e firme nos títulos; o resto usa o texto do sistema.
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }
}

struct EloRaisedBase<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        // só a parte preta: sem a borda verde embaixo
        shape.fill(LinearGradient(colors: [Color(hex: 0x191F1B), Color(hex: 0x080D0A)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.025)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.32), radius: 5, y: 4)
        .allowsHitTesting(false)
    }
}

struct EloRaisedFace<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        GeometryReader { geometry in
            Image("ForestSelectorFace")
                .resizable()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.68), Color(hex: 0x60824D).opacity(0.68)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
                .background {
                    shape.fill(Color(hex: 0x405B34)).offset(y: 2)
                }
        }
        .allowsHitTesting(false)
    }
}

struct EloRaisedPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed ? 2 : 0)
            .opacity(isEnabled ? 1 : 0.55)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct EloRoundIcon: View {
    let symbol: String
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.39, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            .frame(width: size, height: size)
            .eloRaisedControl(Circle())
            .accessibilityHidden(true)
    }
}

struct EloSheetPanel: ViewModifier {
    let edge: Edge

    func body(content: Content) -> some View {
        let side = edge == .trailing
        let shape = side
            ? UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 28, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
        return content.background {
            ZStack {
                shape.fill(.thinMaterial)
                shape.fill(Elo.panel.opacity(0.62))
            }
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .ignoresSafeArea(edges: side ? [.trailing, .vertical] : .bottom)
        }
    }
}

struct EloFloor: ViewModifier {
    let edge: Edge

    func body(content: Content) -> some View {
        let horizontal = edge == .trailing || edge == .leading
        let fadeLength: CGFloat = 64                     // só uma faixa curta de transição antes do conteúdo
        let start: UnitPoint = switch edge { case .bottom: .top; case .top: .bottom; case .trailing: .leading; case .leading: .trailing }
        let end: UnitPoint = switch edge { case .bottom: .bottom; case .top: .top; case .trailing: .trailing; case .leading: .leading }
        let ramp = LinearGradient(colors: [.clear, .black], startPoint: start, endPoint: end)
        // máscara: a faixa de transição e, dali até a beirada da tela, desfoque cheio
        let mask = Group {
            if horizontal {
                HStack(spacing: 0) { ramp.frame(width: fadeLength); Rectangle() }
            } else {
                VStack(spacing: 0) { ramp.frame(height: fadeLength); Rectangle() }
            }
        }
        return content.background {
            ZStack {
                Rectangle().fill(.thinMaterial)
                Rectangle().fill(Elo.panel.opacity(0.5))
            }
            .mask(mask)
            .padding(horizontal ? .leading : .top, -fadeLength)   // a transição fica antes do conteúdo
            .padding(horizontal ? .vertical : .horizontal, horizontal ? -600 : -80)   // e passa das laterais (deitado: a altura toda)
            .padding(edge == .bottom ? .bottom : edge == .top ? .top : edge == .trailing ? .trailing : .leading, -240) // vai até a beirada
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

extension View {
    func eloRaisedControl<S: InsettableShape>(_ shape: S, selected: Bool = false) -> some View {
        background {
            if selected { EloRaisedFace(shape: shape) } else { EloRaisedBase(shape: shape) }
        }
        .contentShape(shape)
    }
    /// Desfoque sem caixa que sobe do pé da tela.
    func eloFloor(from edge: Edge = .bottom) -> some View { modifier(EloFloor(edge: edge)) }
    /// Painel com borda definida, preso à beirada (embaixo, ou à direita com o celular deitado).
    func eloSheetPanel(_ edge: Edge = .bottom) -> some View { modifier(EloSheetPanel(edge: edge)) }
}
#endif
