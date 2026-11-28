#if DEBUG
import CoreGraphics
import RedeKit
import simd

/// The same rounded routes drive the quiet drawing and the designers' moving lights.
struct AlbumFlowScene: Equatable {
    struct Node: Equatable {
        let point: CGPoint
        let radius: Float
        var isSelected = false
        var isCore = false
    }

    struct Strand: Equatable {
        let curves: [AlbumNetworkLayout.Curve]
        let width: Float
    }

    let nodes: [Node]
    let strands: [Strand]

    func buffers() -> (nodes: [GPUNode], edges: [GPUEdge], children: [UInt32], riders: Int) {
        func vector(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x), Float(point.y)) }
        let core = nodes.first(where: \.isCore).map { vector($0.point) }
        let gpuNodes = nodes.enumerated().map { index, node in
            GPUNode(pos: vector(node.point), radius: node.radius, appear: 1,
                    selected: node.isSelected ? 1 : 0, phase: Float(index) * 1.7,
                    pad: SIMD2(0, node.isCore ? 1 : 0))
        }

        let plans = strands.filter { !$0.curves.isEmpty }
        var firstEdge: [SIMD2<Float>: [UInt32]] = [:]
        var index = 0
        for strand in plans {
            if let start = strand.curves.first?.start {
                firstEdge[vector(start), default: []].append(UInt32(index))
            }
            index += strand.curves.count
        }

        var edges: [GPUEdge] = []
        var children: [UInt32] = []
        var totalWeight: Float = 0
        for strand in plans {
            guard let start = strand.curves.first else { continue }
            var depth = core.map { simd_distance($0, vector(start.start)) } ?? 0
            for (offset, curve) in strand.curves.enumerated() {
                var edge = GPUEdge()
                edge.p0 = vector(curve.start)
                edge.p1 = vector(curve.first)
                edge.p2 = vector(curve.second)
                edge.p3 = vector(curve.end)
                edge.growth = 1
                edge.length = max(1, (simd_distance(edge.p0, edge.p3) + simd_distance(edge.p0, edge.p1)
                                   + simd_distance(edge.p1, edge.p2) + simd_distance(edge.p2, edge.p3)) / 2)
                edge.pad = strand.width
                edge.dist0 = depth
                depth += edge.length
                edge.dist1 = depth
                edge.tone0 = min(1, edge.dist0 / 350)
                edge.tone1 = min(1, edge.dist1 / 350)
                edge.childStart = UInt32(children.count)
                let outgoing = offset + 1 < strand.curves.count
                    ? [UInt32(edges.count + 1)] : firstEdge[edge.p3, default: []]
                children.append(contentsOf: outgoing)
                edge.childCount = UInt32(outgoing.count)
                totalWeight += edge.length * (0.4 + 1.2 * strand.width)
                edge.cdf = totalWeight
                edges.append(edge)
            }
        }
        if totalWeight > 0 {
            for index in edges.indices { edges[index].cdf /= totalWeight }
        }
        return (gpuNodes, edges, children, min(strands.count * 720, 32_000))
    }
}
#endif
