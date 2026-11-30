import SwiftUI

/// Dicas sutis de gesto. Cada uma aparece até a pessoa fazer o que ela descreve; depois some para
/// sempre. Só uma por vez em cada tela, na ordem dada pela tela.
enum CoachTip: String, CaseIterable {
    // floresta
    case openTree, rotateForest, zoomForest, shakeTree
    // rede
    case chooseAll, highlightPerson, openPhoto, zoomNetwork
    // polaroid
    case openOriginal, swipePhotos

    var text: LocalizedStringKey {
        switch self {
        case .openTree: "Toque numa árvore para abrir"
        case .rotateForest: "Arraste para girar a floresta"
        case .zoomForest: "Afaste ou junte dois dedos para aproximar"
        case .shakeTree: "Chacoalhe o celular para as fotos caírem da árvore"
        case .chooseAll: "Toque na árvore para escolher todas as pessoas"
        case .highlightPerson: "Toque numa pessoa para acender as fotos dela"
        case .openPhoto: "Toque numa foto para abri-la"
        case .zoomNetwork: "Junte dois dedos para ver a rede de longe"
        case .openOriginal: "Toque na polaroid para ver a foto original"
        case .swipePhotos: "Deslize para o lado para ver as outras fotos"
        }
    }

    var symbol: String {
        switch self {
        case .openTree, .chooseAll, .highlightPerson, .openPhoto, .openOriginal: "hand.tap"
        case .rotateForest: "hand.draw"
        case .zoomForest, .zoomNetwork: "hand.pinch"
        case .shakeTree: "iphone.radiowaves.left.and.right"
        case .swipePhotos: "hand.point.up.left.and.text"
        }
    }
}

@MainActor @Observable
final class CoachTips {
    static let shared = CoachTips()
    private static let key = "coachTipsDone"

    private(set) var done: Set<String>

    private init() {
        done = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    /// A pessoa fez o gesto: a dica não volta.
    func complete(_ tip: CoachTip) {
        guard !done.contains(tip.rawValue) else { return }
        done.insert(tip.rawValue)
        UserDefaults.standard.set(Array(done), forKey: Self.key)
    }

    func next(of tips: [CoachTip]) -> CoachTip? {
        tips.first { !done.contains($0.rawValue) }
    }
}

/// A cápsula da dica: aparece com um leve atraso e some quando o gesto é feito.
struct CoachTipView: View {
    let tips: [CoachTip]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        let tip = CoachTips.shared.next(of: tips)
        ZStack {
            if let tip, visible {
                Label(tip.text, systemImage: tip.symbol)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .id(tip)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityLabel(tip.text)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: tip)
        .animation(.easeInOut(duration: 0.35), value: visible)
        .task(id: tip) {
            // espera um pouco: a dica não compete com a tela que acabou de abrir
            visible = false
            guard tip != nil else { return }
            try? await Task.sleep(for: .seconds(1.2))
            visible = true
        }
    }
}
