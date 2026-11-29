#if DEBUG
import AVFoundation

/// Detecta sopro no microfone. `level(dt:)` devolve 0...1: sobe rápido quando você sopra
/// e decai suave. O microfone só fica ligado enquanto a tela da rede está aberta.
nonisolated final class BlowMonitor: @unchecked Sendable {
    static let shared = BlowMonitor()

    /// Recriado a cada início: um motor reaproveitado guarda o formato de áudio antigo e,
    /// se o hardware mudou (outra taxa de amostragem, fone, AirPods), o `installTap` aborta o app.
    private var engine: AVAudioEngine?
    /// Quantas telas pediram o microfone. Ao trocar de rede, a tela nova pode chamar `start`
    /// antes de a antiga chamar `stop`: com a contagem, o microfone continua ligado.
    private var users = 0
    private var wanted: Bool { users > 0 }
    private let lock = NSLock()
    private var peak: Float = 0       // maior nível medido desde a última leitura
    private var smoothed: Float = 0
    private var running = false
    var isRecording: Bool { running }
    private var lowPass: Float = 0

    private(set) var permissionDenied = false

    func start() {
        users += 1
        guard !running else { return }
        // Sem a descrição de uso no Info.plist o iOS derruba o app ao pedir o microfone.
        // Então, se ela faltar, o sopro fica desligado em vez de crashar.
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            NSLog("BlowMonitor: falta NSMicrophoneUsageDescription no Info.plist; sopro desativado.")
            permissionDenied = true
            return
        }
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted {
                    if self.wanted { self.begin() }
                } else {
                    self.permissionDenied = true
                }
            }
        }
    }

    func stop() {
        users = max(users - 1, 0)
        guard !wanted, running else { return }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        running = false
        lock.lock(); peak = 0; lock.unlock()
        smoothed = 0
        SoundScape.shared.recordingDidStop()
    }

    private func begin() {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // .measurement desliga o ganho automático e o processamento de voz, que apagariam o sopro
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            NSLog("BlowMonitor: sessão de áudio: \(error)")
            return
        }

        // motor novo: ele lê o formato do hardware AGORA, depois de a sessão ser ativada
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hw = input.inputFormat(forBus: 0)
        let format = input.outputFormat(forBus: 0)
        // O tap só aceita o formato que o nó entrega; se o hardware e o nó discordam (troca de
        // rota no meio do caminho), instalar abortaria o app. Melhor ficar sem sopro desta vez.
        guard format.sampleRate > 0, format.channelCount > 0,
              hw.sampleRate == format.sampleRate else {
            NSLog("BlowMonitor: formato de áudio indisponível (hw %.0f Hz, nó %.0f Hz); sopro desativado.",
                  hw.sampleRate, format.sampleRate)
            return
        }

        let rate = Float(format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer, sampleRate: rate)
        }
        do {
            try engine.start()
            self.engine = engine
            running = true
        } catch {
            input.removeTap(onBus: 0)
            NSLog("BlowMonitor: engine: \(error)")
        }
    }

    /// Roda na thread de áudio.
    private func process(_ buffer: AVAudioPCMBuffer, sampleRate: Float) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }

        // filtro passa-baixa (~300 Hz): o sopro é quase todo grave, a fala não
        let a = min(2 * .pi * 300 / sampleRate, 1)
        var total: Float = 0
        var low: Float = 0
        var y = lowPass
        for i in 0..<n {
            let x = data[i]
            y += a * (x - y)
            total += x * x
            low += y * y
        }
        lowPass = y

        let rms = sqrt(total / Float(n))
        let db = 20 * log10(max(rms, 1e-7))
        let loud = min(max((db + 36) / 22, 0), 1)            // -36 dBFS -> 0, -14 dBFS -> 1

        let ratio = total > 0 ? low / total : 0
        let t = min(max((ratio - 0.20) / 0.40, 0), 1)
        let bassy = 0.25 + 0.75 * (t * t * (3 - 2 * t))      // smoothstep: sopro mexe tudo, fala e ruído quase nada

        let level = min(loud * bassy * AppSettings.micSensitivity, 1)
        lock.lock()
        peak = max(peak, level)
        lock.unlock()
    }

    /// Nível atual do sopro (0...1). Chamar uma vez por frame.
    func level(dt: Float) -> Float {
        lock.lock()
        let p = peak
        peak = 0
        lock.unlock()
        smoothed = max(p, smoothed * exp(-dt * 3.5))
        if smoothed < 0.002 { smoothed = 0 }
        return smoothed
    }
}
#endif
