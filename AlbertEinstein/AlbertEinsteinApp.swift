import SwiftData
import SwiftUI

@main
struct AlbertEinsteinApp: App {
    @Environment(\.scenePhase) private var scenePhase

    #if DEBUG
    init() { MainActor.assumeIsolated { CascadeRepro.runIfRequested() } }
    #endif

    var body: some Scene {
        WindowGroup {
            if let container = Undo.container {
                Group {
                    #if DEBUG
                    if FusionPreview.isEnabled {
                        FusionPreview()
                    } else {
                        ForestView()
                    }
                    #else
                    ForestView()
                    #endif
                }
                // Undo owns the container: it decides when changes are saved (RN10).
                .modelContainer(container)
            } else {
                Text("Não foi possível abrir suas árvores. Tente abrir o app de novo.")
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { Undo.save() }
        }
    }
}
