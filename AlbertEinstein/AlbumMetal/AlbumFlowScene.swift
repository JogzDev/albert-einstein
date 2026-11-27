#if DEBUG
import CoreGraphics
import simd

/// Curves prepared by the album, shared by the static drawing and the Metal renderer.
struct AlbumFlowScene: Equatable {
    static let trunkID = "trunk"
    static let growthDuration = 0.75

    struct Node: Equatable {
        let id: String
        let point: CGPoint
    }

    struct Curve: Equatable {
        let start: Node
        let end: Node
        let control: CGPoint
        /// Nil denotes a branch from the trunk. Connections are weighted by shared photo count.
        let strength: Float?

        var isBranch: Bool { strength == nil }
    }

    let nodes: [Node]
    let curves: [Curve]
    let growingID: String?
    let selectedIDs: Set<String>

    func highlighted(_ curve: Curve) -> Bool {
        if selectedIDs.isEmpty { return true }
        if curve.isBranch { return selectedIDs.contains(curve.end.id) }
        if selectedIDs.count > 1 { return selectedIDs.contains(curve.start.id) && selectedIDs.contains(curve.end.id) }
        return selectedIDs.contains(curve.start.id) || selectedIDs.contains(curve.end.id)
    }

    func buffers() -> (nodes: [GPUNode], edges: [GPUEdge], children: [UInt32], growing: Int?, riders: Int) {
        func vector(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x), Float(point.y)) }
        let curves = curves.filter(highlighted)
        let startIDs = Dictionary(grouping: curves.indices) { curves[$0].start.id }
        let trunk = nodes.first?.point ?? .zero
        let distances = nodes.map { simd_distance(vector($0.point), vector(trunk)) }
        let outer = max(distances.max() ?? 1, 1)
        let distance = Dictionary(uniqueKeysWithValues: zip(nodes.map(\.id), distances))
        let gpuNodes = nodes.enumerated().map { index, node in
            GPUNode(pos: vector(node.point), radius: index == 0 ? 13 : 17,
                    appear: node.id == growingID ? 0 : 1,
                    selected: selectedIDs.contains(node.id) ? 1 : 0,
                    phase: Float(index) * 1.7,
                    pad: SIMD2(0, 1))
        }
        var children: [UInt32] = []
        var totalWeight: Float = 0
        var growingBranch: Int?
        var edges: [GPUEdge] = []
        for curve in curves {
            let a = vector(curve.start.point), b = vector(curve.end.point), c = vector(curve.control)
            let startDepth = distance[curve.start.id, default: 0]
            let endDepth = distance[curve.end.id, default: 0]
            var edge = GPUEdge()
            edge.p0 = a
            edge.p1 = a + (c - a) * (2.0 / 3.0)
            edge.p2 = b + (c - b) * (2.0 / 3.0)
            edge.p3 = b
            let isGrowing = curve.isBranch && curve.end.id == growingID
            if isGrowing { growingBranch = edges.count }
            edge.growth = isGrowing ? 0 : 1
            edge.length = max(1, simd_distance(a, b) * 1.16)
            edge.childStart = UInt32(children.count)
            let outgoing = startIDs[curve.end.id, default: []]
            children.append(contentsOf: outgoing.map(UInt32.init))
            edge.childCount = UInt32(outgoing.count)
            edge.pad = curve.strength.map { 0.12 + 0.54 * $0 } ?? 0.9
            edge.dist0 = startDepth
            edge.dist1 = endDepth
            let kind: Float = curve.strength.map { 1 + ($0 * 4).rounded() } ?? 0
            edge.tone0 = kind * 10 + startDepth / outer
            edge.tone1 = kind * 10 + endDepth / outer
            totalWeight += edge.length * (0.4 + 1.2 * edge.pad)
            edge.cdf = totalWeight
            edges.append(edge)
        }
        if totalWeight > 0 {
            for index in edges.indices { edges[index].cdf /= totalWeight }
        }
        return (gpuNodes, edges, children, growingBranch, min(edges.count * 1_050, 110_000))
    }
}
#endif
