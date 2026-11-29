#if DEBUG
import CoreMotion

/// Mede o quanto o celular está sendo balançado: energia de 0 a 1 que sobe com o
/// movimento e decai sozinha. O renderer lê `level(dt:)` a cada frame.
nonisolated final class ShakeMonitor: @unchecked Sendable {
    static let shared = ShakeMonitor()

    private let motion = CMMotionManager()
    private var energy: Float = 0
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 60.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let d = data else { return }
            let a = d.userAcceleration
            let accel = Float(sqrt(a.x * a.x + a.y * a.y + a.z * a.z))        // em g
            let r = d.rotationRate
            let spin = Float(sqrt(r.x * r.x + r.y * r.y + r.z * r.z))           // rad/s
            // ignora o tremor normal da mão; um balanço firme chega perto de 1
            let drive = max((accel - 0.10) / 0.9, (spin - 1.5) / 7.0) * AppSettings.motionSensitivity
            if drive > 0 { self.energy = max(self.energy, min(drive, 1.2)) }
        }
    }

    /// Desliga o sensor (fora da rede ninguém lê o movimento).
    func stop() {
        guard started else { return }
        started = false
        motion.stopDeviceMotionUpdates()
        energy = 0
    }

    /// Energia atual (0...1), com decaimento suave.
    func level(dt: Float) -> Float {
        energy *= exp(-dt * 1.5)
        if energy < 0.001 { energy = 0 }
        return min(energy, 1)
    }
}
#endif
