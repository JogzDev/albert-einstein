import Foundation
import SwiftUI

struct PolaroidNote: Codable, Equatable {
    var text = ""
    // Preserve ink in existing notes when their text is edited.
    private var strokes: [[CGPoint]] = []

    init(data: Data? = nil) {
        if let data, let note = try? JSONDecoder().decode(Self.self, from: data) { self = note }
    }

    func encode() throws -> Data? {
        var note = self
        note.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.text.isEmpty || !note.strokes.isEmpty else { return nil }
        return try JSONEncoder().encode(note)
    }
}

struct PolaroidNoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PolaroidNote
    @State private var failed = false
    let save: (Data?) -> Void

    init(note: PolaroidNote, save: @escaping (Data?) -> Void) {
        _draft = State(initialValue: note)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                TextField("Escreva na polaroid", text: $draft.text, axis: .vertical)
                    .font(.body)
                    .lineLimit(3...6)
                    .accessibilityIdentifier("polaroidNoteInput")
                    .padding(14)
                    .environment(\.colorScheme, .light)
                    .foregroundStyle(BotanicalStyle.polaroidCaption)
                    .background(BotanicalStyle.polaroidPaper, in: .rect(cornerRadius: 12))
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

    private func saveDraft() {
        do {
            save(try draft.encode())
            dismiss()
        } catch {
            failed = true
        }
    }
}
