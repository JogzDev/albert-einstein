#if DEBUG
import AVFoundation
import Foundation

/// Som da floresta, gerado em código (sem arquivos de áudio): vento e passarinhos de dia; grilos,
/// um ar mais abafado e uma coruja de noite; mais os sons dos gestos (folhas, "plim", toque).
/// Usa a sessão `.ambient`: respeita o botão de silêncio do iPhone e deixa a música do usuário tocar.
nonisolated final class SoundScape: @unchecked Sendable {
    static let shared = SoundScape()

    private let engine = AVAudioEngine()
    private let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    /// Lidos pela thread de áudio: 0 = ganho do dia, 1 = ganho da noite, 2 = geral.
    private let params = UnsafeMutablePointer<Float>.allocate(capacity: 8)
    private var players: [AVAudioPlayerNode] = []
    private var nextPlayer = 0
    private let ambienceMixer = AVAudioMixerNode()
    private var ambienceVolume: Float = 1
    private let animalPlayer = AVAudioPlayerNode()
    private var rustle: [AVAudioPCMBuffer] = []
    private var bells: [AVAudioPCMBuffer] = []
    private var tap: AVAudioPCMBuffer?
    private var chirps: [AVAudioPCMBuffer] = []
    private var hoot: AVAudioPCMBuffer?
    private var ambientNode: AVAudioSourceNode?
    private var built = false
    private var night = false
    private var enabled = true
    private var paused = false
    private var life: Timer?

    private init() {
        params[0] = 1; params[1] = 0; params[2] = 0; params[3] = 0; params[4] = 0; params[5] = 1; params[6] = 1
    }

    // MARK: Controle

    func configure(enabled: Bool) {
        self.enabled = enabled
        if enabled && !paused { start() } else { stop() }
    }

    func setAmbienceVolume(_ volume: Double) {
        ambienceVolume = Float(min(max(volume, 0), 1))
        if built { ambienceMixer.outputVolume = ambienceVolume }
    }

    private var effectsVolume: Float = 1
    func setEffectsVolume(_ volume: Double) { effectsVolume = Float(min(max(volume, 0), 1)) }

    private var birdScale: Double = 1

    /// Chuva: 0 (nada) a 1 (temporal). Um chiado suave de gotas, que entra e sai devagar.
    func setRain(_ level: Float) { params[3] = min(max(level, 0), 1) }

    func setNight(_ on: Bool) {
        night = on
        params[0] = on ? 0 : 1
        params[1] = on ? 1 : 0
    }

    func resume() {
        paused = false
        if enabled { start() }
    }

    func pause() {
        paused = true
        stop()
    }

    func recordingDidStop() {
        if enabled && !paused {
            start()
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func start() {
        do {
            let session = AVAudioSession.sharedInstance()
            if !BlowMonitor.shared.isRecording {
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch { return }
        if !built { build() }
        if !engine.isRunning { try? engine.start() }
        params[2] = 1
        params[0] = night ? 0 : 1; params[1] = night ? 1 : 0
        life?.invalidate()
        life = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func stop() {
        params[2] = 0
        life?.invalidate(); life = nil
        if engine.isRunning { engine.pause() }
    }

    private var nextBird: TimeInterval = 0
    private var nextHoot: TimeInterval = 0
    private func tick() {
        guard enabled, engine.isRunning else { return }
        let now = Date.timeIntervalSinceReferenceDate
        if !night, now > nextBird {
            nextBird = now + Double.random(in: 3...9) * birdScale
            if let b = chirps.randomElement() { playAnimal(b, volume: Float.random(in: 0.25...0.5)) }
        }
        if night, now > nextHoot {
            nextHoot = now + Double.random(in: 18...40)
            if let h = hoot { playAnimal(h, volume: 0.35) }
        }
    }

    /// Amostra do som da floresta (um passarinho), tocada quando a pessoa mexe no volume dela no painel.
    func previewForest() {
        if let b = chirps.randomElement() { playAnimal(b, volume: 0.5) }
    }

    private func playAnimal(_ buffer: AVAudioPCMBuffer, volume: Float) {
        guard enabled, built, engine.isRunning, ambienceMixer.outputVolume > 0 else { return }
        animalPlayer.volume = volume
        animalPlayer.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !animalPlayer.isPlaying { animalPlayer.play() }
    }

    /// Crescendo da abertura: acorde grave que sobe, com um brilho no fim (~6 s).
    func introSwell() {
        guard enabled else { return }
        if !built { start() }
        guard built, engine.isRunning, !players.isEmpty else { return }
        let dur = 7.0
        var ph = [0.0, 0.0, 0.0, 0.0, 0.0]
        let freqs: [Double] = [55, 82.4, 110, 164.8, 220]
        let buf = make(dur) { t, _ in
            let u = t / dur
            let rise = pow(min(1, u / 0.72), 2.2)
            let tail = u > 0.72 ? exp(-(u - 0.72) * 9) : 1
            var s = 0.0
            for i in 0..<5 {
                ph[i] += 2 * .pi * freqs[i] * (1 + 0.003 * sin(t * 0.7 + Double(i))) / 44100
                s += sin(ph[i]) * (i < 2 ? 0.5 : 0.28)
            }
            // brilho de sinos no clímax
            let bell = (u > 0.7 ? 1.0 : 0.0) * exp(-(u - 0.7) * 14) * (sin(2 * .pi * 880 * t) + 0.5 * sin(2 * .pi * 1318 * t)) * 0.35
            return Float((s * rise * tail + bell) * 0.16)
        }
        play(buf, volume: 0.9)
    }

    // MARK: Efeitos dos gestos

    func rustleLeaves(volume: Float = 0.6) { if let b = rustle.randomElement() { play(b, volume: volume) } }
    func bell() { if let b = bells.randomElement() { play(b, volume: 0.5) } }
    func softTap() { if let t = tap { play(t, volume: 0.7) } }

    private func play(_ buffer: AVAudioPCMBuffer, volume: Float) {
        guard enabled, built, engine.isRunning, !players.isEmpty else { return }
        let p = players[nextPlayer]
        nextPlayer = (nextPlayer + 1) % players.count
        p.volume = volume * effectsVolume
        p.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !p.isPlaying { p.play() }
    }

    // MARK: Montagem

    private func build() {
        built = true
        // 1) fundo contínuo: vento, ar abafado da noite e grilos, tudo num nó só
        let p = params
        var t: Double = 0
        var seed: UInt32 = 2463534242
        var lpWind: Float = 0, lpPad: Float = 0, lpPad2: Float = 0
        var dayG: Float = 0, nightG: Float = 0, master: Float = 0
        var lpRain: Float = 0, rainG: Float = 0
        let dt = 1.0 / 44100.0
        let node = AVAudioSourceNode(format: fmt) { _, _, frames, abl -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            guard let out = list[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            for i in 0..<Int(frames) {
                seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                let white = Float(seed) / Float(UInt32.max) * 2 - 1
                // vento: ruído suave cuja "cor" e força variam devagar (rajadas)
                let gust = Float(0.55 + 0.45 * sin(2 * .pi * 0.07 * t + 1.3 * sin(2 * .pi * 0.013 * t)))
                let cutoff = Float(0.012 + 0.010 * (0.5 + 0.5 * sin(2 * .pi * 0.11 * t)))
                lpWind += cutoff * (white - lpWind)
                let wind = lpWind * 7 * gust * 0.12 * p[6]
                // ar abafado da noite: grave, quase sem brilho
                lpPad += 0.004 * (white - lpPad)
                lpPad2 += 0.01 * (lpPad - lpPad2)
                let pad = lpPad2 * 14 * 0.09
                // grilos: três "vozes" que ligam e desligam em ritmos diferentes
                var crickets: Float = 0
                for (k, f) in [(2.2, 4300.0), (2.7, 4700.0), (3.1, 5100.0)] {
                    let gate = max(0, sin(2 * .pi * k * t + f))
                    let g = Float(pow(gate, 6))
                    crickets += g * Float(sin(2 * .pi * f * t)) * 0.012 * p[5]
                }
                // ganhos com rampa (trocas de dia e noite suaves, ~2 s)
                dayG += (p[0] - dayG) * 0.000012
                nightG += (p[1] - nightG) * 0.000012
                master += (p[2] - master) * 0.00006
                // chuva: ruído sem os graves, com um tremido lento
                lpRain += 0.12 * (white - lpRain)
                rainG += (p[3] - rainG) * 0.000012
                let drizzle = (white - lpRain) * 0.07 * (0.8 + 0.2 * Float(sin(2 * .pi * 0.4 * t)))
                // cigarras: zumbido agudo que cresce e some devagar (só de dia, no verão)
                let swell = Float(max(0, 0.45 + sin(2 * .pi * 0.11 * t) + 0.5 * sin(2 * .pi * 0.043 * t)))
                let cicada = Float(sin(2 * .pi * 4800 * t)) * (0.55 + 0.45 * Float(sin(2 * .pi * 34 * t))) * swell * 0.0075
                var s = (cicada * p[4] * dayG + drizzle * rainG + wind * dayG + (pad * 0.8 + wind * 0.35 + crickets) * nightG) * master
                s = max(-0.9, min(0.9, s))
                out[i] = s
                t += dt
            }
            return noErr
        }
        ambientNode = node
        engine.attach(ambienceMixer)
        engine.attach(animalPlayer)
        engine.attach(node)
        engine.connect(node, to: ambienceMixer, format: fmt)
        engine.connect(animalPlayer, to: ambienceMixer, format: fmt)
        engine.connect(ambienceMixer, to: engine.mainMixerNode, format: fmt)
        ambienceMixer.outputVolume = ambienceVolume

        // 2) tocadores para os sons curtos
        for _ in 0..<6 {
            let pl = AVAudioPlayerNode()
            engine.attach(pl)
            engine.connect(pl, to: engine.mainMixerNode, format: fmt)
            players.append(pl)
        }
        // 3) os sons curtos
        for _ in 0..<3 { rustle.append(makeRustle()) }
        for f in [523.25, 587.33, 659.25, 783.99, 880.0] { bells.append(makeBell(f)) }
        tap = makeTap()
        for _ in 0..<5 { chirps.append(makeChirp()) }
        hoot = makeHoot()
        engine.mainMixerNode.outputVolume = 0.9
    }

    private func make(_ seconds: Double, _ gen: (Double, Int) -> Float) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(seconds * 44100)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        b.frameLength = n
        let d = b.floatChannelData![0]
        for i in 0..<Int(n) { d[i] = gen(Double(i) / 44100, i) }
        return b
    }

    /// Farfalhar: ruído agudo em "estalinhos" que se espalham e vão sumindo.
    private func makeRustle() -> AVAudioPCMBuffer {
        var lp: Float = 0
        var env: Float = 0, target: Float = 0
        let dur = Double.random(in: 1.1...1.6)
        return make(dur) { t, i in
            if i % 700 == 0 { target = Float.random(in: 0...1) }
            env += (target - env) * 0.01
            let white = Float.random(in: -1...1)
            lp += 0.25 * (white - lp)
            let hp = white - lp                              // tira o grave
            let a = Float(min(1, t / 0.06)) * Float(exp(-t * (2.4 / dur)))
            return hp * env * env * a * 0.45
        }
    }

    /// "Plim": sino curto com três parciais que caem juntos.
    private func makeBell(_ f: Double) -> AVAudioPCMBuffer {
        make(1.2) { t, _ in
            let a = sin(2 * .pi * f * t) * exp(-t * 4.5)
                  + 0.4 * sin(2 * .pi * f * 2.76 * t) * exp(-t * 8)
                  + 0.15 * sin(2 * .pi * f * 5.4 * t) * exp(-t * 14)
            let attack = min(1, t / 0.004)
            return Float(a * attack * 0.28)
        }
    }

    /// Toque macio: batida grave curta.
    private func makeTap() -> AVAudioPCMBuffer {
        var phase = 0.0
        return make(0.22) { t, _ in
            phase += 2 * .pi * (55 + 90 * exp(-t * 14)) / 44100
            return Float(sin(phase) * exp(-t * 22) * 0.6 + Double.random(in: -1...1) * exp(-t * 90) * 0.08)
        }
    }

    /// Passarinho: duas ou três notinhas que sobem ou descem rápido.
    private func makeChirp() -> AVAudioPCMBuffer {
        let notes = Int.random(in: 2...4)
        let f0 = Double.random(in: 2300...3400)
        let up = Bool.random()
        let gap = 0.12
        var phase = 0.0
        return make(Double(notes) * gap + 0.1) { t, _ in
            let k = Int(t / gap)
            guard k < notes else { return 0 }
            let u = (t - Double(k) * gap) / 0.09
            guard u < 1 else { return 0 }
            let f = f0 * (up ? 1 + 0.35 * u : 1.35 - 0.35 * u) + 60 * sin(2 * .pi * 40 * t)
            phase += 2 * .pi * f / 44100
            return Float(sin(phase) * pow(sin(.pi * u), 0.7) * 0.22)
        }
    }

    /// Coruja: dois "uuu" graves, o segundo um pouco mais baixo.
    private func makeHoot() -> AVAudioPCMBuffer {
        make(1.6) { t, _ in
            func note(_ start: Double, _ f: Double) -> Double {
                let u = (t - start) / 0.42
                guard u >= 0, u < 1 else { return 0 }
                let env = pow(sin(.pi * u), 1.3)
                return env * (sin(2 * .pi * f * t) + 0.35 * sin(2 * .pi * f * 2 * t) + 0.12 * sin(2 * .pi * f * 3 * t))
            }
            return Float((note(0.1, 330) + note(0.7, 290)) * 0.18)
        }
    }
}
#endif
