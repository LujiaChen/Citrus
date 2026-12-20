import Foundation
import AppKit

enum Theme {
    static let accent = NSColor(srgbRed: 1.0, green: 0.44, blue: 0.18, alpha: 1.0)
}

enum Feedback {
    /// Crisp ~11ms mechanical crown tick with a tiny 2.2kHz transient + 620Hz woody body.
    private static let tickSoundData: Data = makeTickWAV()
    /// Soft ~24ms upward tactile "pop" distinct from slice ticks.
    private static let openSoundData: Data = makeOpenPopWAV()
    /// Warm, restrained two-note glass/wood chime (D5 -> A5) with soft harmonics.
    private static let successSoundData: Data = makeSoftSuccessWAV()

    private static var soundPools: [String: [NSSound]] = [:]
    private static var lastTickSoundTime: CFAbsoluteTime = 0
    private static let tickSoundCooldown: CFAbsoluteTime = 0.025

    @MainActor
    private static func playWAV(_ data: Data, key: String) {
        var pool = soundPools[key] ?? []
        if let idle = pool.first(where: { !$0.isPlaying }) {
            idle.play()
            return
        }
        if pool.count < 3, let created = NSSound(data: data) {
            created.play()
            pool.append(created)
            soundPools[key] = pool
        } else if let oldest = pool.first {
            oldest.stop()
            oldest.play()
        }
    }

    @MainActor
    static func sliceChanged() {
        let settings = AppSettings.shared
        if settings.hapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        if settings.soundFeedback {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastTickSoundTime >= tickSoundCooldown {
                lastTickSoundTime = now
                playWAV(tickSoundData, key: "tick")
            }
        }
    }

    @MainActor
    static func wheelOpened() {
        let settings = AppSettings.shared
        if settings.hapticFeedback {
            let performer = NSHapticFeedbackManager.defaultPerformer
            performer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                performer.perform(.levelChange, performanceTime: .now)
            }
        }
        if settings.soundFeedback {
            playWAV(openSoundData, key: "open")
        }
    }

    @MainActor
    static func success() {
        let settings = AppSettings.shared
        if settings.hapticFeedback {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        if settings.soundFeedback {
            playWAV(successSoundData, key: "success")
        }
    }

    // MARK: - Tactile Sound Synthesizers

    private static func envelope(t: Double, duration: Double, attack: Double, release: Double) -> Double {
        let fadeIn: Double = t < attack ? 0.5 * (1.0 - cos(.pi * t / max(attack, 1e-6))) : 1.0
        let remaining = duration - t
        let fadeOut: Double = remaining < release ? 0.5 * (1.0 - cos(.pi * max(remaining, 0) / max(release, 1e-6))) : 1.0
        return fadeIn * fadeOut
    }

    private static func makeTickWAV() -> Data {
        let sampleRate = 44100.0
        let duration = 0.011
        let count = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: count)

        var seed: UInt64 = 0x517cc1b727220a95
        func nextNoise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed >> 1) % 20000 - 10000) / 10000.0
        }

        // Light one-pole low-pass (~2.6kHz) so the impulse stays crisp on MacBook speakers.
        let rc = 1.0 / (2.0 * .pi * 2600.0)
        let dt = 1.0 / sampleRate
        let alpha = dt / (rc + dt)
        var lpState = 0.0

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let noise = nextNoise() * exp(-t * 950.0)
            lpState += alpha * (noise - lpState)

            let crispHead = sin(2.0 * .pi * 2200.0 * t) * exp(-t * 1400.0) * 0.42
            let body = sin(2.0 * .pi * 620.0 * t) * exp(-t * 360.0) * 0.62
            let win = envelope(t: t, duration: duration, attack: 0.0005, release: 0.0025)
            let raw = (lpState * 0.55 + crispHead + body) * win * 0.42
            samples[i] = Int16(max(-1.0, min(1.0, raw)) * Double(Int16.max))
        }
        return wrapPCM16WAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    private static func makeOpenPopWAV() -> Data {
        let sampleRate = 44100.0
        let duration = 0.024
        let count = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: count)

        // Subtle upward pitch sweep (380Hz -> 620Hz) for an unmistakable open confirmation.
        var phase = 0.0
        let dt = 1.0 / sampleRate
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let progress = min(1.0, t / duration)
            let freq = 380.0 + (620.0 - 380.0) * pow(progress, 0.7)
            phase += 2.0 * .pi * freq * dt

            let body = sin(phase) * exp(-t * 145.0)
            let overtone = sin(phase * 2.0) * exp(-t * 280.0) * 0.22
            let win = envelope(t: t, duration: duration, attack: 0.0012, release: 0.005)
            let raw = (body + overtone) * win * 0.34
            samples[i] = Int16(max(-1.0, min(1.0, raw)) * Double(Int16.max))
        }
        return wrapPCM16WAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    private static func makeSoftSuccessWAV() -> Data {
        let sampleRate = 44100.0
        let duration = 0.18
        let count = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: count)

        let note1Freq = 587.33 // D5
        let note2Freq = 880.00 // A5
        let note2Start = 0.048
        let note1Dur = 0.105
        let note2Dur = duration - note2Start

        for i in 0..<count {
            let t = Double(i) / sampleRate
            var v = 0.0
            if t < note1Dur {
                let w1 = envelope(t: t, duration: note1Dur, attack: 0.003, release: 0.025)
                let fundamental = sin(2.0 * .pi * note1Freq * t)
                let harmonic = sin(2.0 * .pi * note1Freq * 2.0 * t) * 0.18
                v += (fundamental + harmonic) * exp(-t * 28.0) * w1 * 0.22
            }
            if t >= note2Start {
                let st = t - note2Start
                let w2 = envelope(t: st, duration: note2Dur, attack: 0.003, release: 0.035)
                let fundamental = sin(2.0 * .pi * note2Freq * st)
                let harmonic = sin(2.0 * .pi * note2Freq * 2.0 * st) * 0.16
                v += (fundamental + harmonic) * exp(-st * 22.0) * w2 * 0.24
            }
            samples[i] = Int16(max(-1.0, min(1.0, v)) * Double(Int16.max))
        }
        return wrapPCM16WAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    private static func wrapPCM16WAV(samples: [Int16], sampleRate: UInt32) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let fileSize = UInt32(36) + dataSize
        var data = Data()
        data.reserveCapacity(Int(fileSize + 8))

        func appendASCII(_ str: String) { data.append(contentsOf: str.utf8) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; data.append(Data(bytes: &le, count: 4)) }
        func appendU16(_ v: UInt16) { var le = v.littleEndian; data.append(Data(bytes: &le, count: 2)) }

        appendASCII("RIFF")
        appendU32(fileSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(sampleRate)
        appendU32(sampleRate * 2)
        appendU16(2)
        appendU16(16)
        appendASCII("data")
        appendU32(dataSize)
        samples.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: samples.count * 2
            ))
        }
        return data
    }
}
