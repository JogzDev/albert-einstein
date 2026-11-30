#if DEBUG
import simd
import SwiftData
import SwiftUI

/// Miniatura de uma rede: o formato aproximado do que ela vira ao abrir. A árvore no centro,
/// as pessoas num anel ligadas a ela, e cada foto ligada a quem aparece nela (fotos de várias
/// pessoas ficam entre elas; de uma só, para fora).
struct AlbumNetworkThumbnail: View {
    let album: Album

    var body: some View {
        let graph = Self.graph(for: album)
        Canvas { context, size in
            let inset: CGFloat = 12
            let scale = (min(size.width, size.height) - inset * 2) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: center.x + p.x * scale, y: center.y + p.y * scale)
            }

            var lines = Path()
            for person in graph.people { lines.move(to: center); lines.addLine(to: point(person)) }
            for photo in graph.photos {
                for index in photo.people { lines.move(to: point(graph.people[index])); lines.addLine(to: point(photo.pos)) }
            }

            var glow = context
            glow.addFilter(.blur(radius: 3))
            glow.stroke(lines, with: .color(Elo.thread.opacity(0.55)), lineWidth: 2.4)
            context.stroke(lines, with: .color(Elo.thread.opacity(0.7)), lineWidth: 0.8)

            func dot(_ p: CGPoint, _ r: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(color))
            }
            for photo in graph.photos { dot(point(photo.pos), 1.8, Elo.cream.opacity(0.85)) }
            for person in graph.people { dot(point(person), 3.2, Elo.thread) }
            dot(center, graph.people.isEmpty ? 3 : 4.2, Elo.leaf)
        }
        .accessibilityHidden(true)
    }

    private struct Graph {
        var people: [SIMD2<Double>] = []
        var photos: [(pos: SIMD2<Double>, people: [Int])] = []
    }

    private static func graph(for album: Album) -> Graph {
        // quem aparece em cada foto (só rostos nomeados), na ordem salva da rede
        var members: [(id: String, people: [String])] = []
        var seen: Set<String> = []
        for photo in album.photos {
            var ids: [String] = []
            for face in photo.faces where !face.isDeleted {
                guard let id = face.person?.id.uuidString, !ids.contains(id) else { continue }
                ids.append(id)
            }
            seen.formUnion(ids)
            if !ids.isEmpty { members.append((photo.localIdentifier, ids)) }
        }
        let saved = album.personOrder.filter { seen.contains($0) }
        let order = Array((saved + seen.subtracting(saved).sorted()).prefix(FocusPeople.maxPeople))
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })

        var graph = Graph()
        let n = order.count
        guard n > 0 else { return graph }
        let ring = n == 1 ? 0.45 : 0.62
        graph.people = (0..<n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi - .pi / 2
            return SIMD2(cos(a), sin(a)) * ring
        }
        for member in members.prefix(60) {
            let people = member.people.compactMap { index[$0] }
            guard !people.isEmpty else { continue }
            let jitter = Self.noise(member.id)
            var pos: SIMD2<Double>
            if people.count == 1 {
                // foto de uma pessoa só: para fora do anel, num leque em volta dela
                let base = graph.people[people[0]]
                let out = simd_length(base) > 0 ? base / simd_length(base) : SIMD2(0, -1)
                let side = SIMD2(-out.y, out.x)
                pos = base + out * (0.22 + 0.12 * jitter.x) + side * (jitter.y - 0.5) * 0.36
            } else {
                // de várias: entre elas, puxada um pouco para dentro
                pos = people.map { graph.people[$0] }.reduce(.zero, +) / Double(people.count)
                pos *= 0.82
                pos += (jitter - 0.5) * 0.12
            }
            let length = simd_length(pos)
            if length > 0.98 { pos *= 0.98 / length }
            graph.photos.append((pos, people))
        }
        return graph
    }

    /// Dois números estáveis (0...1) a partir do id da foto: a miniatura não muda a cada abertura.
    private static func noise(_ text: String) -> SIMD2<Double> {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return SIMD2(Double(hash & 0xFFFF) / 65535, Double((hash >> 16) & 0xFFFF) / 65535)
    }
}
#endif
