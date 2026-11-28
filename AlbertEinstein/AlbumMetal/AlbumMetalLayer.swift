#if DEBUG
import MetalKit
import RedeKit
import SwiftUI

struct AlbumMetalLayer: View {
    let graph: AlbumFlowScene
    let camera: AlbumNetworkCamera
    let isVisible: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pipelines: FlowPipelines?

    var body: some View {
        Color.clear
            .overlay {
                if isVisible, !graph.strands.isEmpty, phase == .active, !reduceMotion, let pipelines {
                    MetalView(graph: graph, camera: camera, pipelines: pipelines)
                }
            }
            .task { pipelines = await MetalWarmup.pipelines.value }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct MetalView: UIViewRepresentable {
        let graph: AlbumFlowScene
        let camera: AlbumNetworkCamera
        let pipelines: FlowPipelines

        func makeUIView(context: Context) -> AlbumMTKView {
            let view = AlbumMTKView(frame: .zero, device: pipelines.device)
            view.isOpaque = false
            view.layer.isOpaque = false
            view.backgroundColor = .clear
            view.colorPixelFormat = FlowPipelines.screenFormat
            view.autoResizeDrawable = false
            view.preferredFramesPerSecond = 30
            view.isPaused = true
            view.isUserInteractionEnabled = false
            view.renderer = FlowRenderer(pipelines: pipelines)
            view.delegate = view.renderer
            return view
        }

        func updateUIView(_ view: AlbumMTKView, context: Context) {
            view.renderer?.update(graph, camera: camera)
            view.refresh()
        }

        static func dismantleUIView(_ view: AlbumMTKView, coordinator: ()) {
            view.isPaused = true
            view.delegate = nil
            view.renderer = nil
        }
    }
}

private final class AlbumMTKView: MTKView {
    var renderer: FlowRenderer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = min(contentScaleFactor, 2)
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if drawableSize != size { drawableSize = size }
        refresh()
    }

    func refresh() {
        let hasCurves = renderer?.hasCurves == true
        isHidden = !hasCurves
        isPaused = !hasCurves || window == nil || bounds.isEmpty
    }
}
#endif
