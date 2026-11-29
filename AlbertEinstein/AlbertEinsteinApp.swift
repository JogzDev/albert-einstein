import SwiftData
import SwiftUI

@main
struct AlbertEinsteinApp: App {
    @Environment(\.scenePhase) private var scenePhase

    #if DEBUG
    init() { MainActor.assumeIsolated { CascadeRepro.runIfRequested() } }
    #endif

    static var opensLegacyDiagnostics: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        return FaceStats.isRequested || FaceExport.isRequested || FaceIndex.ReanalysisRepro.isRequested || GalleryRepro.isRequested
            || defaults.integer(forKey: "faceBench") > 0 || defaults.bool(forKey: "faceBenchWipe")
            || defaults.bool(forKey: "demoSynthetic") || defaults.integer(forKey: "demoTree") > 0
            || ProcessInfo.processInfo.arguments.contains("-demoFamily")
        #else
        return false
        #endif
    }

    var body: some Scene {
        WindowGroup {
            if let container = Undo.container {
                Group {
                    if Self.opensLegacyDiagnostics {
                        ForestView()
                    } else {
                        FusionPreview()
                    }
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
