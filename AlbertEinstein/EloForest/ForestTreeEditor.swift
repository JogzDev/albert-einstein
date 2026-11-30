import Metal
import SceneKit
import SwiftData
import SwiftUI

/// Criar (ou editar) uma árvore: nome, cor e formato da copa, como no Elo.
struct ForestTreeEditor: View {
    var editing: Tree? = nil
    /// Só na edição: excluir a árvore (já confirmado aqui).
    var onDelete: (() -> Void)? = nil
    /// Nome, cor, formato e a data de plantio (que define o desenho dos galhos).
    let onSave: (String, UInt32, TreeShape, Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color = Color(hex: 0x5FB548)
    @State private var shape: TreeShape = .round
    /// A mesma data na prévia e na árvore plantada: o que você vê é o que vai para a floresta.
    @State private var plantedAt = Date()
    @State private var confirmingDelete = false
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Celular deitado: modelo girando à esquerda, opções à direita.
    private var landscape: Bool { verticalSize == .compact }

    static let palette: [UInt32] = [
        0x5FB548, 0x2E8B57, 0x9ACD32, 0xF2B134, 0xE8743B, 0xD94A6A,
        0xC77DFF, 0x6C8CFF, 0x4CC9C0, 0xF4A6C1, 0xB0B7C3, 0x8B5E3C,
    ]

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if landscape {
                    HStack(spacing: 0) {
                        preview
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // as opções rolam; o carrossel de formatos encosta na borda direita
                        ScrollView {
                            form(carousel: true)
                                .padding(.leading, 8)
                                .padding(.vertical, 12)
                        }
                        .scrollIndicators(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            preview.frame(height: 200)
                            form(carousel: false)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle(editing == nil ? "Nova árvore" : "Editar árvore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Elo.panel)
        .tint(Elo.leaf)
        .preferredColorScheme(.dark)
        .onAppear {
            guard let editing else { return }
            let look = TreeShape.look(of: editing)
            name = editing.name
            color = Color(hex: look.colorHex)
            shape = look.shape
            plantedAt = editing.createdAt
        }
    }

    private var preview: some View {
        TreeLive3D(shape: shape, colorHex: color.hexValue, date: plantedAt)
            .background(RadialGradient(colors: [color.opacity(0.22), .clear], center: .center,
                                       startRadius: 0, endRadius: 140))
            .accessibilityHidden(true)
    }

    /// Em pé os formatos ficam numa grade; deitado, num carrossel que sangra para a direita.
    private func form(carousel: Bool) -> some View {
        let edge: CGFloat = carousel ? 20 : 0     // margem direita de tudo, menos do carrossel
        return VStack(alignment: .leading, spacing: 20) {
            TextField("Nome da árvore", text: $name,
                      prompt: Text("Nome da árvore (ex.: Família)").foregroundStyle(.white.opacity(0.4)))
                .submitLabel(.done)
                .padding(14)
                .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(.white)
                .accessibilityIdentifier("treeNameField")
                .padding(.trailing, edge)

            section("Cor")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
                ForEach(Array(Self.palette.enumerated()), id: \.element) { index, hex in
                    let on = color.hexValue == hex
                    Button { color = Color(hex: hex) } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 38, height: 38)
                            .overlay(Circle().strokeBorder(.white, lineWidth: on ? 3 : 0))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(EloRaisedPressStyle())
                    .accessibilityLabel("Cor \(index + 1)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.trailing, edge)

            section("Formato")
            if carousel {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(TreeShape.allCases) { choice in shapeCard(choice).frame(width: 112) }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                // o último card visível fica cortado na borda: dá para ver que desliza
                .contentMargins(.trailing, 20, for: .scrollContent)
                .ignoresSafeArea(.container, edges: .trailing)     // sangra até a beirada da tela
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                    ForEach(TreeShape.allCases) { choice in shapeCard(choice) }
                }
            }

            Button {
                onSave(title, color.hexValue, shape, plantedAt)
                dismiss()
            } label: {
                Text(editing == nil ? "Plantar árvore" : "Salvar")
                    .font(.headline)
                    .foregroundStyle(Elo.cream)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .eloRaisedControl(Capsule())
            }
            .buttonStyle(EloRaisedPressStyle())
            .disabled(title.isEmpty)
            .padding(.trailing, edge)

            if let editing, let onDelete {
                // destrutiva no fim, separada do Salvar e sempre com confirmação
                Button(role: .destructive) { confirmingDelete = true } label: {
                    Label("Excluir árvore", systemImage: "trash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.black.opacity(0.45), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.trailing, edge)
                .confirmationDialog("Excluir esta árvore?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Excluir árvore", role: .destructive) {
                        dismiss()
                        onDelete()
                    }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text("“\(editing.name)” e as redes dela serão apagadas. As fotos continuam na Galeria.")
                }
            }
        }
    }

    private func shapeCard(_ choice: TreeShape) -> some View {
        Button { shape = choice } label: {
            VStack(spacing: 6) {
                TreeShapeThumb(shape: choice, colorHex: color.hexValue, date: plantedAt)
                    .frame(height: 84)
                Text(choice.name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.white.opacity(choice == shape ? 0.12 : 0.04),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(choice == shape ? Elo.leaf : .white.opacity(0.12),
                              lineWidth: choice == shape ? 2 : 1))
        }
        .buttonStyle(EloRaisedPressStyle())
        .accessibilityAddTraits(choice == shape ? .isSelected : [])
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(.white.opacity(0.7)).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Prévia 3D, feita pelo mesmo construtor da floresta

private enum TreePreview {
    static func makeScene(shape: TreeShape, colorHex: UInt32, date: Date, aspect: CGFloat, spin: Bool)
        -> (scene: SCNScene, camera: SCNNode) {
        let scene = SCNScene()
        scene.background.contents = UIColor.clear

        // árvore de mentira, nunca guardada: só para o construtor
        let model = Tree(name: "")
        model.createdAt = date
        model.shape = shape.rawValue
        model.colorHex = Int(colorHex)
        let built = TreeBuilder.build(ForestTreeInfo(tree: model, index: 0))
        for name in ["label", "ring", "shadow"] {
            built.node.childNode(withName: name, recursively: false)?.removeFromParentNode()
        }
        built.node.eulerAngles.y = 0.6
        if spin { built.node.runAction(.repeatForever(.rotateBy(x: 0, y: 2 * .pi, z: 0, duration: 22))) }
        scene.rootNode.addChildNode(built.node)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 520
        ambient.light?.color = UIColor(red: 0.72, green: 0.82, blue: 0.95, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1100
        sun.light?.color = UIColor(red: 1.0, green: 0.88, blue: 0.72, alpha: 1)
        sun.position = SCNVector3(10, 18, 12)
        sun.look(at: SCNVector3(0, 1.5, 0))
        scene.rootNode.addChildNode(sun)

        let fov: CGFloat = 32
        let t = tan(fov * .pi / 360)
        let h = CGFloat(built.top), w = CGFloat(built.radius) * 2
        let distance = max((h / 2 * 1.14) / t, (w / 2 * 1.14) / (t * max(aspect, 0.2)))
        let camera = SCNCamera()
        camera.fieldOfView = fov
        camera.zNear = 0.1
        camera.zFar = 300
        let node = SCNNode()
        node.camera = camera
        node.position = SCNVector3(0, Float(h / 2 + h * 0.06), Float(distance))
        node.look(at: SCNVector3(0, Float(h / 2), 0))
        scene.rootNode.addChildNode(node)
        return (scene, node)
    }


    private static let thumbnailQueue = DispatchQueue(label: "TreeThumbnails", qos: .userInitiated)
    private static let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        return cache
    }()

    private nonisolated struct Snapshot: @unchecked Sendable {
        let scene: SCNScene
        let camera: SCNNode

        func image() -> UIImage {
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = scene
            renderer.pointOfView = camera
            return renderer.snapshot(atTime: 0, with: CGSize(width: 192, height: 192),
                                     antialiasingMode: .multisampling2X)
        }
    }

    static func snapshot(shape: TreeShape, colorHex: UInt32, date: Date) async -> UIImage {
        let key = "\(shape.rawValue)-\(colorHex)-\(date.timeIntervalSinceReferenceDate)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        let (scene, camera) = makeScene(shape: shape, colorHex: colorHex, date: date, aspect: 1, spin: false)
        let snapshot = Snapshot(scene: scene, camera: camera)
        let image = await withCheckedContinuation { continuation in
            thumbnailQueue.async { continuation.resume(returning: snapshot.image()) }
        }
        thumbnails.setObject(image, forKey: key)
        return image
    }
}

/// Árvore 3D girando devagar (destaque no topo da folha).
private struct TreeLive3D: UIViewRepresentable {
    let shape: TreeShape
    let colorHex: UInt32
    let date: Date

    final class Coordinator { var key = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let key = "\(shape.rawValue)-\(colorHex)-\(date.timeIntervalSinceReferenceDate)"
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        let (scene, camera) = TreePreview.makeScene(shape: shape, colorHex: colorHex, date: date, aspect: 2.2, spin: true)
        view.scene = scene
        view.pointOfView = camera
        view.isPlaying = true
    }
}

private struct TreeShapeThumb: View {
    let shape: TreeShape
    let colorHex: UInt32
    let date: Date
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(colorHex)-\(date.timeIntervalSinceReferenceDate)") {
            // a grade monta uma árvore por vez, para a folha não travar (e espera a cor parar de mudar)
            let wait = 120 + (TreeShape.allCases.firstIndex(of: shape) ?? 0) * 70
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return }
            let thumbnail = await TreePreview.snapshot(shape: shape, colorHex: colorHex, date: date)
            guard !Task.isCancelled else { return }
            image = thumbnail
        }
    }
}
