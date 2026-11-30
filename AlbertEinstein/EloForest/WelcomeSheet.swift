#if DEBUG
import SwiftUI

/// Boas-vindas da primeira abertura, em quatro etapas. A pessoa avança no próprio ritmo (botão ou
/// deslizando) e pode pular. Fechar leva à floresta vazia, onde Plantar Árvore começa a primeira.
struct WelcomeSheet: View {
    static let seenKey = "welcomeSeen"

    var start: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Deitado a altura é curta: símbolo e espaços menores.
    private var compact: Bool { verticalSize == .compact }
    @State private var step = 0

    private struct Step {
        let icon: String
        let title: String
        let text: String
    }

    private let steps = [
        Step(icon: "tree", title: "Uma árvore para cada história",
             text: "Cada árvore guarda um capítulo da sua vida: a turma, a família, uma viagem."),
        Step(icon: "photo.stack", title: "Fotos que viram rede",
             text: "Escolha até 60 fotos. O app reconhece quem aparece nelas e liga quem esteve junto."),
        Step(icon: "person.2", title: "Siga um rosto",
             text: "Toque em alguém para ver as fotos dessa pessoa, ou escolha várias para achar as que vocês dividem."),
        Step(icon: "lock.iphone", title: "Só seu",
             text: "Os rostos são analisados no próprio aparelho. Suas fotos não saem dele."),
    ]

    private var isLast: Bool { step == steps.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $step) {
                ForEach(steps.indices, id: \.self) { index in
                    page(index).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            footer
        }
        .background(Elo.panel.ignoresSafeArea())
        .presentationDetents([.large])
        .presentationBackground(Elo.panel)
        .preferredColorScheme(.dark)
    }

    /// Progresso em traços e o Pular.
    private var header: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index <= step ? Elo.leaf : Elo.cream.opacity(0.18))
                        .frame(height: 4)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Etapa \(step + 1) de \(steps.count)")

            Button("Pular") { start() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Elo.cream.opacity(0.75))
                .frame(minHeight: 44)
                .opacity(isLast ? 0 : 1)
                .disabled(isLast)
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
    }

    private func page(_ index: Int) -> some View {
        let item = steps[index]
        return ScrollView {
            VStack(spacing: 0) {
                // o espaço fica em todas as etapas, para o símbolo não mudar de altura ao avançar
                VStack(spacing: 6) {
                    Text("Nós: Mapas de Afetos")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Elo.leaf)
                    Text("Suas memórias têm raízes")
                        .font(.title2.bold())
                        .foregroundStyle(Elo.cream)
                }
                .multilineTextAlignment(.center)
                .opacity(index == 0 ? 1 : 0)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHidden(index != 0)
                .padding(.bottom, compact ? 14 : 36)

                Image(systemName: item.icon)
                    .font(.system(size: compact ? 52 : 88, weight: .regular))
                    .foregroundStyle(Elo.leaf)
                    .frame(height: compact ? 64 : 120)
                    .symbolEffect(.bounce, options: .nonRepeating, value: step == index)
                    .accessibilityHidden(true)
                    .padding(.bottom, compact ? 14 : 32)

                Text(item.title)
                    .font(.title.bold())
                    .foregroundStyle(Elo.cream)
                    .padding(.bottom, 12)
                Text(item.text)
                    .font(.body)
                    .foregroundStyle(Elo.cream.opacity(0.78))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 32)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity, minHeight: 0)
            .containerRelativeFrame(.vertical, alignment: .center) { length, _ in length }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var footer: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if isLast {
                start()
            } else {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { step += 1 }
            }
        } label: {
            Text(isLast ? "Plantar minha primeira árvore" : "Próximo")
                .font(.headline)
                .foregroundStyle(Elo.cream)
                .frame(maxWidth: .infinity, minHeight: 50)
                .eloRaisedControl(Capsule())
                .contentTransition(.opacity)
        }
        .buttonStyle(EloRaisedPressStyle())
        .padding(.horizontal, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: 560)
    }
}

#Preview {
    Color.black.sheet(isPresented: .constant(true)) { WelcomeSheet {} }
}
#endif
