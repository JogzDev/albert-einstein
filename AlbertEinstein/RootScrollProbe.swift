#if DEBUG
import UIKit

/// Same CADisplayLink timestamp protocol as V1a/V2b: ten seconds to y=64,000.
@MainActor final class RootScrollProbe: NSObject {
    private var link: CADisplayLink?
    private var previous: CFTimeInterval?
    private var deltas: [Double] = []
    private var workload = ""
    private var firstMetalFrame = 0
    private var firstMetalSkip = 0
    func start(moments: Int, roots: Int, nodes: Int, metal: Bool) {
        workload = "moments=\(moments) roots=\(roots) nodes=\(nodes) metal=\(metal)"
        firstMetalFrame = RootLightRenderer.submittedFrames
        firstMetalSkip = RootLightRenderer.skippedFrames
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ sender: CADisplayLink) {
        if let previous { deltas.append((sender.timestamp - previous) * 1000) }
        previous = sender.timestamp
    }
    func finish() {
        link?.invalidate(); link = nil
        let sorted = deltas.sorted()
        guard !sorted.isEmpty else { return }
        let text = "scroll \(workload) selected=Eu samples=\(sorted.count) ms"
            + " p50=\(sorted[sorted.count / 2]) p95=\(sorted[Int(Double(sorted.count) * 0.95)])"
            + " max=\(sorted.last!) over33ms=\(sorted.filter { $0 > 33.4 }.count)"
            + " over100ms=\(sorted.filter { $0 > 100 }.count)"
            + " metalFrames=\(RootLightRenderer.submittedFrames - firstMetalFrame)"
            + " metalSkipped=\(RootLightRenderer.skippedFrames - firstMetalSkip)"
            + " metalTargetBytes=\(RootLightRenderer.targetBytes)"
        print(text)
        try? text.write(to: URL.temporaryDirectory.appending(path: "root-scroll.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
