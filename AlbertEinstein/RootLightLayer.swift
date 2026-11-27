import MetalKit
import SwiftUI

/// Cached samples in points, in the same coordinate space as the underlying drawing.
/// Distances start at zero and are nondecreasing along the entire root, across tile boundaries.
nonisolated struct RootLightPolyline: Identifiable, Equatable, Sendable {
    let id: String
    let points: [CGPoint]
    let cumulativeLengths: [CGFloat]
    /// Linear RGB, shared by riders and aura. The head tends towards white.
    let color: SIMD3<Float>

    var length: CGFloat { cumulativeLengths.last ?? 0 }

    var isValid: Bool {
        guard points.count >= 2, points.count == cumulativeLengths.count,
              cumulativeLengths.first == 0, Float(length).isFinite, length > 0,
              color.x.isFinite, color.y.isFinite, color.z.isFinite else { return false }
        for index in points.indices {
            guard Float(points[index].x).isFinite, Float(points[index].y).isFinite,
                  Float(cumulativeLengths[index]).isFinite else { return false }
            if index > 0, cumulativeLengths[index] < cumulativeLengths[index - 1] { return false }
        }
        return true
    }
}

/// Place in a viewport-sized background behind the SwiftUI roots. Cached geometry is uploaded only
/// when paths or selection change. Scrolling changes only `viewportOrigin`, in drawing points.
/// Set `isVisible` to false while an album, sheet or navigation destination obscures the roots.
struct RootLightLayer: View {
    let polylines: [RootLightPolyline]
    let selectedIDs: Set<String>
    var viewportOrigin: CGPoint = .zero
    var isVisible = true

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var globalFrame = CGRect.zero

    var body: some View {
        RootLightMetalView(
            polylines: polylines, selectedIDs: selectedIDs, viewportOrigin: viewportOrigin,
            active: appeared && !globalFrame.isEmpty && isVisible && !reduceMotion && scenePhase == .active
        )
        // Geometry changes trigger UIKit's clipping-ancestor check even when retained by a lazy stack.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { globalFrame = $0 }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RootLightMetalView: UIViewRepresentable {
    let polylines: [RootLightPolyline]
    let selectedIDs: Set<String>
    let viewportOrigin: CGPoint
    let active: Bool

    func makeUIView(context: Context) -> RootLightMTKView {
        let view = RootLightMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.isOpaque = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.isUserInteractionEnabled = false
        view.renderer = RootLightRenderer(view: view)
        view.delegate = view.renderer
        return view
    }

    func updateUIView(_ view: RootLightMTKView, context: Context) {
        view.renderer?.update(polylines: polylines, selectedIDs: selectedIDs, origin: viewportOrigin)
        view.requestedActive = active
        view.refreshPlayback()
    }

    static func dismantleUIView(_ view: RootLightMTKView, coordinator: ()) {
        view.requestedActive = false
        view.refreshPlayback()
        view.delegate = nil
        view.renderer = nil
    }
}

final class RootLightMTKView: MTKView {
    var renderer: RootLightRenderer?
    var requestedActive = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshPlayback()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshPlayback()
    }

    func refreshPlayback() {
        // Our own layer opacity hides the last drawable while paused, so it cannot determine
        // visibility on resume. SwiftUI's enclosing visibility and clipping still apply.
        var visible = window != nil && !isHidden
        if let window { visible = visible && convert(bounds, to: window).intersects(window.bounds) }
        var ancestor = superview
        while let parent = ancestor {
            visible = visible && !parent.isHidden && parent.alpha > 0
            if parent.clipsToBounds {
                visible = visible && convert(bounds, to: parent).intersects(parent.bounds)
            }
            ancestor = parent.superview
        }
        let running = requestedActive && visible && renderer?.hasVisibleSelection(in: bounds.size) == true
        #if DEBUG
        let state = "requested=\(requestedActive) visible=\(visible) bounds=\(bounds.size) running=\(running)"
        if RootLightRenderer.playbackState != state {
            RootLightRenderer.playbackState = state
            if UserDefaults.standard.bool(forKey: "demoScrollBench") {
                print("ROOT_LIGHTS playback \(state) submitted=\(RootLightRenderer.submittedFrames)")
            }
        }
        #endif
        renderer?.setRunning(running, view: self)
    }
}
