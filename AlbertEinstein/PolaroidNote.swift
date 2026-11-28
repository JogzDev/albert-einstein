import Foundation
import SwiftUI

struct PolaroidNote: Codable, Equatable {
    var text = ""
    var strokes: [[CGPoint]] = []

    init(data: Data? = nil) {
        if let data, let note = try? JSONDecoder().decode(Self.self, from: data) { self = note }
    }

    var isEmpty: Bool { text.isEmpty && strokes.isEmpty }

    func encode() throws -> Data? {
        var note = self
        note.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? nil : try JSONEncoder().encode(note)
    }
}

struct PolaroidInk: Shape {
    let strokes: [[CGPoint]]

    func path(in rect: CGRect) -> Path {
        func point(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: rect.minX + normalized.x * rect.width, y: rect.minY + normalized.y * rect.height)
        }
        return Path { path in
            for stroke in strokes {
                guard let start = stroke.first else { continue }
                let first = point(start)
                path.move(to: first)
                if stroke.count == 1 {
                    path.addLine(to: CGPoint(x: first.x + 0.5, y: first.y))
                    continue
                }
                for (before, after) in zip(stroke, stroke.dropFirst()) {
                    let a = point(before), b = point(after)
                    path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
                if let last = stroke.last { path.addLine(to: point(last)) }
            }
        }
    }
}

struct PolaroidNoteEditor: View {
    private enum Mode: Hashable { case typing, handwriting }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingText: Bool
    @State private var draft: PolaroidNote
    @State private var mode: Mode
    @State private var liveStroke: [CGPoint] = []
    @State private var failed = false
    let save: (Data?) -> Void

    init(note: PolaroidNote, save: @escaping (Data?) -> Void) {
        _draft = State(initialValue: note)
        _mode = State(initialValue: note.text.isEmpty && !note.strokes.isEmpty ? .handwriting : .typing)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Picker("Escrever na polaroid", selection: $mode) {
                    Text("Digitar").tag(Mode.typing)
                    Text("À mão").tag(Mode.handwriting)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { editingText = false }

                if mode == .typing {
                    TextField("Escreva na polaroid", text: $draft.text, axis: .vertical)
                        .font(.body)
                        .lineLimit(3...6)
                        .focused($editingText)
                        .accessibilityIdentifier("polaroidNoteInput")
                        .padding(14)
                        .environment(\.colorScheme, .light)
                        .foregroundStyle(BotanicalStyle.polaroidCaption)
                        .background(BotanicalStyle.polaroidPaper, in: .rect(cornerRadius: 12))
                } else {
                    inkPad
                    Button("Desfazer traço", systemImage: "arrow.uturn.backward") {
                        if !draft.strokes.isEmpty { draft.strokes.removeLast() }
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(draft.strokes.isEmpty)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .background { BotanicalPaper().ignoresSafeArea() }
            .navigationTitle("Escrever na polaroid")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Guardar", action: saveDraft) }
            }
        }
        .preferredColorScheme(.dark)
        .alert("Não foi possível guardar a anotação.", isPresented: $failed) { Button("OK") {} }
    }

    private var inkPad: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let strokes = liveStroke.isEmpty ? draft.strokes : draft.strokes + [liveStroke]
            ZStack {
                BotanicalStyle.polaroidPaper
                if strokes.isEmpty {
                    Text("Escreva com o dedo")
                        .font(.subheadline)
                        .foregroundStyle(BotanicalStyle.polaroidCaption.opacity(0.65))
                }
                PolaroidInk(strokes: strokes)
                    .stroke(BotanicalStyle.polaroidCaption, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard size.width > 0, size.height > 0 else { return }
                    let x = min(1, max(0, value.location.x / size.width))
                    let y = min(1, max(0, value.location.y / size.height))
                    liveStroke.append(CGPoint(x: x, y: y))
                }
                .onEnded { _ in
                    if !liveStroke.isEmpty { draft.strokes.append(liveStroke) }
                    liveStroke = []
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Área de escrita à mão")
            .accessibilityIdentifier("polaroidInkPad")
        }
        .frame(height: 92)
    }

    private func saveDraft() {
        do {
            save(try draft.encode())
            dismiss()
        } catch {
            failed = true
        }
    }
}
