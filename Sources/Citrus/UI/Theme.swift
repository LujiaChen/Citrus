import Foundation
import AppKit

enum Theme {
    static let accent = NSColor(srgbRed: 1.0, green: 0.44, blue: 0.18, alpha: 1.0)
}

enum Feedback {
    /// Ultra-short (~4.5ms) soft mechanical crown/wood tick — zero electronic beep!
    private static let tickSoundData: Data = makeMechanicalClickWAV(durationMs: 4.5, cutoffFreq: 950, bodyFreq: 320, volume: 0.20)
    private static let openSoundData: Data = makeMechanicalClickWAV(durationMs: 6.0, cutoffFreq: 680, bodyFreq: 220, volume: 0.14)
    private static let successSoundData: Data = makeSoftSuccessWAV()

    private static var soundPools: [String: [NSSound]] = [:]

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
            playWAV(tickSoundData, key: "tick")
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

    // MARK: - Mechanical Impulse / Tactile Click Synthesizer

    private static func makeMechanicalClickWAV(durationMs: Double, cutoffFreq: Double, bodyFreq: Double, volume: Double) -> Data {
        let sampleRate = 44100.0
        let count = Int(sampleRate * durationMs / 1000.0)
        var samples = [Int16](repeating: 0, count: count)

        // Simple deterministic PRNG for repeatable organic transient texture
        var seed: UInt64 = 0x517cc1b727220a95
        func nextNoise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed >> 1) % 20000 - 10000) / 10000.0
        }

        // One-pole low-pass filter to soften the impulse into a muted tactile "da"
        let rc = 1.0 / (2.0 * .pi * cutoffFreq)
        let dt = 1.0 / sampleRate
        let alpha = dt / (rc + dt)
        var lpState = 0.0

        for i in 0..<count {
            let t = Double(i) / sampleRate
            let noise = nextNoise() * exp(-t * 1400.0)
            lpState += alpha * (noise - lpState)

            // Tiny low-mid woody body thump (half-cycle damped, never rings like a beep)
            let body = sin(2.0 * .pi * bodyFreq * t) * exp(-t * 900.0) * 0.45
            let raw = (lpState * 1.15 + body) * volume
            let clamped = max(-1.0, min(1.0, raw))
            samples[i] = Int16(clamped * Double(Int16.max))
        }
        return wrapPCM16WAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    private static func makeSoftSuccessWAV() -> Data {
        let sampleRate = 44100.0
        let count = Int(sampleRate * 0.085)
        var samples = [Int16](repeating: 0, count: count)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            var v = 0.0
            if t < 0.04 {
                v += sin(2.0 * .pi * 520.0 * t) * exp(-t * 180.0) * 0.14
            }
            if t >= 0.032 {
                let st = t - 0.032
                v += sin(2.0 * .pi * 780.0 * st) * exp(-st * 130.0) * 0.12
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
