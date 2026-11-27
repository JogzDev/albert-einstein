import RedeKit
import SwiftUI

/// Owns camera updates so scrolling never invalidates TreeView's SwiftData projection.
struct RootTreeViewport: View {
    let tree: Tree
    let artwork: BotanicalTreeArchive
    let layout: RootLayout
    let names: [String: String]
    @Binding var selected: String?
    let momentTransition: Namespace.ID
    let open: (TreeMoment) -> Void
    let isObscured: Bool
    let growthChanged: (Bool) -> Void
    let momentCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var camera = CameraViewport()
    @State private var didCenter = false
    @State private var tracking = false
    @State private var growing = false
    @State private var lightPolylines: [RootLightPolyline] = []
    private let usesMetalLights = Self.metalLightsEnabled

    private static let metalLightsEnabled: Bool = {
        UserDefaults.standard.register(defaults: ["rootLightsMetal": true])
        return UserDefaults.standard.bool(forKey: "rootLightsMetal")
    }()

    var body: some View {
        GeometryReader { geometry in
            ScrollView([.vertical, .horizontal]) {
                VStack(spacing: 0) {
                    RootNetworkView(
                        layout: layout, names: names, minWidth: geometry.size.width, selected: $selected,
                        momentTransition: momentTransition, open: open,
                        crown: BotanicalTreeCrown(input: .init(tree: tree, momentCount: momentCount), archive: artwork),
                        isObscured: isObscured, usesMetalLights: usesMetalLights,
                        growthChanged: { growing in
                            self.growing = growing
                            growthChanged(growing)
                            if !growing { stopCamera() }
                        },
                        prepareCamera: prepareCamera, followCamera: followCamera,
                        drawingReady: { drawing in
                            camera.origin = drawing.originX
                            lightPolylines = drawing.lightPolylines
                            if !didCenter {
                                didCenter = true
                                scrollPosition.scrollTo(x: max(0, drawing.originX - geometry.size.width / 2), y: 0)
                            }
                        }
                    )
                    if !tree.photos.isEmpty && layout.nodes.isEmpty {
                        VStack(spacing: 12) {
                            Text("Plante alguém para ver suas raízes").font(.title(.title3))
                            Text("As fotos continuam nesta árvore.").foregroundStyle(BotanicalStyle.graphite)
                        }.multilineTextAlignment(.center).padding(28).frame(width: geometry.size.width)
                    }
                    if tree.photos.isEmpty {
                        VStack(spacing: 12) {
                            Text("Nenhuma foto ainda").font(.title(.title3))
                            Text("Traga fotos da Galeria para esta árvore.").font(.body)
                        }
                        .foregroundStyle(BotanicalStyle.graphite)
                        .multilineTextAlignment(.center).padding(28).frame(width: geometry.size.width)
                    }
                }
                .padding(.bottom, layout.bands.isEmpty ? 0 : geometry.size.height * 0.6)
            }
            .defaultScrollAnchor(.top)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, offset in
                camera.offset = offset.y
                if usesMetalLights {
                    camera.lightOrigin = CGPoint(x: offset.x, y: offset.y - BotanicalTreeCrown.height + 20)
                }
            }
            .background {
                if usesMetalLights {
                    RootViewportLights(camera: camera, polylines: lightPolylines, selected: selected,
                                       isVisible: !isObscured && !growing)
                }
            }
            .onAppear { camera.height = geometry.size.height; camera.width = geometry.size.width }
            .onChange(of: geometry.size) { camera.height = geometry.size.height; camera.width = geometry.size.width }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in stopCamera() })
        .onChange(of: selected) {
            guard let selected, let lane = layout.lanes[selected] else { return }
            let x = max(0, camera.origin + CGFloat(lane) * RootDrawing.laneWidth - camera.width / 2)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { scrollPosition.scrollTo(x: x) }
        }
        .onChange(of: isObscured) { if isObscured { stopCamera() } }
        .onChange(of: reduceMotion) { if reduceMotion { stopCamera() } }
        #if DEBUG
        .task {
            guard UserDefaults.standard.bool(forKey: "demoScrollBench") else { return }
            try? await Task.sleep(for: .seconds(7))
            let probe = RootScrollProbe()
            probe.start(moments: layout.bands.count, roots: layout.roots.count, nodes: layout.nodes.count,
                        metal: usesMetalLights)
            withAnimation(.linear(duration: 10)) { scrollPosition.scrollTo(y: 64_000) }
            try? await Task.sleep(for: .seconds(11))
            probe.finish()
        }
        #endif
    }

    private func prepareCamera(_ firstY: CGFloat) async {
        guard !reduceMotion else { return }
        tracking = true
        let y = firstY + BotanicalTreeCrown.height - 20
        if y < camera.offset || y > camera.offset + camera.height {
            withAnimation(.easeInOut(duration: 0.35)) { scrollPosition.scrollTo(y: max(0, y - camera.height * 0.3)) }
            try? await Task.sleep(for: .milliseconds(350))
        }
    }

    private func followCamera(_ firstY: CGFloat, _ lastY: CGFloat, _ duration: Double) {
        guard tracking, !reduceMotion, firstY != lastY else { return }
        withAnimation(.timingCurve(1.0 / 3, 0, 2.0 / 3, 1, duration: duration)) {
            scrollPosition.scrollTo(y: max(0, lastY + BotanicalTreeCrown.height - 20 - camera.height * 0.4))
        }
    }

    private func stopCamera() {
        guard tracking else { return }
        tracking = false
        scrollPosition.scrollTo(y: camera.offset)
    }
}

/// Only the Metal background observes the scroll origin. The rows keep their prepared geometry.
private struct RootViewportLights: View {
    let camera: CameraViewport
    let polylines: [RootLightPolyline]
    let selected: String?
    let isVisible: Bool

    var body: some View {
        RootLightLayer(polylines: polylines, selectedIDs: Set(selected.map { [$0] } ?? []),
                       viewportOrigin: camera.lightOrigin, isVisible: isVisible)
    }
}

@Observable private final class CameraViewport {
    var offset: CGFloat = 0
    var height: CGFloat = 0
    var width: CGFloat = 0
    var origin: CGFloat = 0
    var lightOrigin = CGPoint(x: 0, y: -BotanicalTreeCrown.height + 20)
}
