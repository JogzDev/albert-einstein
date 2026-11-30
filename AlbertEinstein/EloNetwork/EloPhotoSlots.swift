import Foundation
import simd

/// Lugares das fotos, calculados de uma vez: vagas com folga entre si, fora das pessoas e da árvore,
/// e cada foto na vaga livre mais perto de quem aparece nela. Sem simulação de forças.
nonisolated enum EloPhotoSlots {
    /// Distâncias nas unidades da rede.
    private static let gap: Float = 68            // entre duas fotos (uma polaroid tem uns 50 × 61)
    private static let personClear: Float = 66    // da foto ao centro de uma pessoa
    private static let treeClear: Float = 96      // da foto ao centro da árvore

    /// Arrange the selected portraits independently of the full album's outer ring.
    static func peopleInFocus(_ count: Int) -> [SIMD2<Float>] {
        guard count > 0 else { return [] }
        if count == 1 { return [.zero] }
        let radius = max(142, 112 * Float(count) / (2 * .pi))
        let start: Float = count == 2 ? .pi : -.pi / 2 + .pi / Float(count)
        return (0..<count).map { index in
            let angle = start + Float(index) * 2 * .pi / Float(count)
            return SIMD2(cos(angle), sin(angle)) * radius
        }
    }

    /// `people`: posição de cada pessoa à mostra. `photos`: os índices de `people` em cada foto
    /// (o primeiro é a pessoa de onde ela brota). Devolve um lugar por foto, na mesma ordem.
    static func layout(people: [SIMD2<Float>], photos: [[Int]]) -> [SIMD2<Float>] {
        guard !photos.isEmpty, !people.isEmpty else { return [] }
        let shared = photos.indices.filter { photos[$0].count > 1 }
        let centerPhoto = shared.max { (photos[$0].count, -$0) < (photos[$1].count, -$1) }
        let toPlace = photos.indices.filter { $0 != centerPhoto }
        guard !toPlace.isEmpty else { return [.zero] }
        let ringIn = people.map { simd_length($0) }.min() ?? 250
        let ringOut = people.map { simd_length($0) }.max() ?? 320

        // poucas fotos para muito miolo: mais folga entre elas, para ocuparem o espaço
        let inner = max(ringIn - 30, treeClear + gap)
        let area = Float.pi * (inner * inner - treeClear * treeClear)
        var spacing = min(max((area / Float(max(shared.count, 1))).squareRoot() * 0.8, gap), 112)

        // o que cada foto gostaria: entre as pessoas dela; sozinha, do lado de fora da dela
        var wanted = photos.map { ids -> SIMD2<Float> in
            guard ids.count == 1 else {
                return ids.reduce(SIMD2<Float>.zero) { $0 + people[$1] } / Float(ids.count)
            }
            let p = people[ids[0]]
            let out = simd_length(p) > 1 ? simd_normalize(p) : SIMD2<Float>(0, -1)
            return p + out * 100
        }
        // muitas fotos em comum tendem a cair todas no meio: os raios são repartidos por igual na área
        if shared.count > 6 {
            let order = shared.sorted { simd_length(wanted[$0]) < simd_length(wanted[$1]) }
            for (rank, i) in order.enumerated() {
                let f = (Float(rank) + 0.5) / Float(order.count)
                let r = (treeClear * treeClear + f * (inner * inner - treeClear * treeClear)).squareRoot()
                let base = simd_length(wanted[i]) > 1 ? wanted[i] : people[photos[i][0]]
                let angle = atan2(base.y, base.x)
                wanted[i] = SIMD2(cos(angle), sin(angle)) * r
            }
        }

        // vagas numa colmeia que cresce até caber todo mundo com sobra
        var reach = ringOut + 130
        var slots: [SIMD2<Float>] = []
        while true {
            slots = honeycomb(radius: reach, spacing: spacing).filter { slot in
                simd_length(slot) >= treeClear && people.allSatisfy { simd_distance($0, slot) >= personClear }
            }
            if slots.count >= toPlace.count * 5 / 4 + 2 { break }
            if spacing > gap { spacing = max(gap, spacing * 0.92) } else { reach += gap }
        }

        func cost(_ photo: Int, _ slot: SIMD2<Float>) -> Float {
            var value = simd_distance_squared(slot, wanted[photo])
            // foto de uma pessoa só não entra para dentro do anel dela
            if photos[photo].count == 1, simd_length(slot) < simd_length(people[photos[photo][0]]) { value += 250_000 }
            return value
        }

        // as com mais gente escolhem primeiro (têm menos opções); depois trocas que encurtam o caminho
        var taken = [Bool](repeating: false, count: slots.count)
        var chosen = [Int](repeating: 0, count: photos.count)
        for i in toPlace.sorted(by: { (photos[$0].count, $1) > (photos[$1].count, $0) }) {
            let best = slots.indices.filter { !taken[$0] }.min { cost(i, slots[$0]) < cost(i, slots[$1]) }!
            taken[best] = true
            chosen[i] = best
        }
        for _ in 0..<4 {
            var improved = false
            for i in toPlace {
                for j in toPlace where j > i {
                    let now = cost(i, slots[chosen[i]]) + cost(j, slots[chosen[j]])
                    if cost(i, slots[chosen[j]]) + cost(j, slots[chosen[i]]) < now - 1 {
                        chosen.swapAt(i, j)
                        improved = true
                    }
                }
                for s in slots.indices where !taken[s] && cost(i, slots[s]) < cost(i, slots[chosen[i]]) - 1 {
                    taken[chosen[i]] = false
                    taken[s] = true
                    chosen[i] = s
                    improved = true
                }
            }
            if !improved { break }
        }
        return photos.indices.map { $0 == centerPhoto ? .zero : slots[chosen[$0]] }
    }

    private static func honeycomb(radius: Float, spacing: Float) -> [SIMD2<Float>] {
        let row = spacing * Float(3).squareRoot() / 2
        let rows = Int(radius / row), columns = Int(radius / spacing) + 1
        var out: [SIMD2<Float>] = []
        for r in -rows...rows {
            for c in -columns...columns {
                let p = SIMD2(Float(c) * spacing + (r & 1 == 0 ? 0 : spacing / 2), Float(r) * row)
                if simd_length(p) <= radius { out.append(p) }
            }
        }
        return out
    }
}
