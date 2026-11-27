import Foundation

struct ImmersionParry {
    enum Match: Equatable { case first, followUp }
    enum Bands { case full, middle, upper }

    struct Spectrum {
        var full = SIMD32<Float>.zero
        var middle = SIMD32<Float>.zero
        var upper = SIMD32<Float>.zero

        subscript(bands: Bands) -> SIMD32<Float> {
            switch bands {
            case .full: full
            case .middle: middle
            case .upper: upper
            }
        }
    }

    struct ClashSpectrum {
        let treble: SIMD4<Float>
        let lower: Float
        let resonances: SIMD2<Float>
    }

    // Track the ambient upper bands so different agents can share a detector
    // without requiring the same animation mix or sound level.
    private struct SwordClash {
        private var floor = SIMD4<Float>.zero
        private var lastTime: Double?
        private var needsNewOnset = false
        private var quietSince: Double?

        mutating func detect(_ sample: ClashSpectrum, at time: Double, sensitivity: Float, armed: Bool) -> Bool {
            guard let lastTime, time - lastTime <= 0.08 else {
                floor = sample.treble
                lastTime = time
                needsNewOnset = false
                quietSince = nil
                return false
            }
            guard time > lastTime else { return false }
            self.lastTime = time
            let baseline = floor
            floor += (sample.treble - floor) * Float(min(1, (time - lastTime) / 0.146))
            if !isClash(sample, baseline: baseline, sensitivity: sensitivity) {
                if needsNewOnset {
                    let start = quietSince ?? time
                    quietSince = start
                    if time - start >= 0.010 { needsNewOnset = false }
                }
                return false
            }
            quietSince = nil
            guard armed, !needsNewOnset else { return false }
            needsNewOnset = true
            return true
        }

        private func isClash(_ sample: ClashSpectrum, baseline: SIMD4<Float>, sensitivity: Float) -> Bool {
            let bands = sample.treble
            let ringing = sample.resonances
            guard (bands * bands).sum() > 0.057 * 0.057,
                  bands.x > 0.975 * bands.z, bands.y > 0.975 * bands.z,
                  bands.w > 0.59 * sample.lower,
                  ringing.x > 0.43, ringing.y > 0.36 else { return false }
            let rise = bands / (baseline + 0.00137)
            guard rise.min() > 1.48 else { return false }
            let lowPair = min(rise.x, rise.y)
            let highPair = min(rise.z, rise.w)
            let second = min(max(rise.x, rise.y), max(rise.z, rise.w), max(lowPair, highPair))
            let score = (0.25 * rise.min() + 0.75 * second) * sqrt(ringing.x * ringing.y)
            return score > 1.09 - 0.06 * sensitivity && (ringing.y > 0.57 || second > 2.35)
        }
    }

    struct Signature {
        let frames: [SIMD32<Float>]
        let bands: Bands
        let threshold: Float
        let minimumFrame: Float
    }

    enum Bank {
        case rate44, rate48

        init?(effectiveRate: Double) {
            switch effectiveRate {
            case 43_850...44_350: self = .rate44
            case 47_700...48_300: self = .rate48
            default: return nil
            }
        }

        var signatures: [Signature] { self == .rate44 ? Self.signatures44 : Self.signatures48 }

        // Normalized frequency-band measurements at the onset of the light Defensive Assist
        // impact. The source was the public isolated preview for GameBanana Sound 85813.
        private static let reference48 = normalized([
            [-26, -54, -28, 17, 8, -1, 22, -33, -16, 27, -33, -53, 12, 32, -19, 23, 1, 18, 11, 19, 9, 42, 15, 6],
            [-31, -18, 20, 1, -32, -30, -28, -64, -1, -35, 32, 21, 32, 18, -3, -7, 15, 14, 24, 12, 23, 39, 12, -15],
            [-33, -66, -37, 5, 31, 48, 3, -20, 20, -9, 33, 46, -4, 12, 8, -7, -18, -19, 11, 3, 15, 6, -7, -22],
            [-41, -76, -27, 27, 12, -10, 14, -26, -28, -24, 12, 46, 11, 5, 22, 5, -9, 30, 9, 4, 10, 5, 21, 11],
            [-63, -43, -25, -22, -11, 34, -1, -31, 42, 23, -7, 23, 24, -33, 4, 14, -10, 30, 11, 14, 3, 26, 11, -12],
            [-9, -51, -59, -3, -9, -14, -25, -29, 12, 47, 12, -2, -13, 27, 18, 50, 17, 12, 13, -10, 2, 33, -7, -13]
        ])
        private static let reference44 = normalized([
            [-41, -39, -12, -3, 26, -1, 20, -24, -45, 28, -30, -47, 7, 36, -20, 23, 6, 17, 12, 18, 7, 41, 18, 0],
            [-41, -5, 14, -3, 11, -25, -37, -68, -21, -1, 39, 49, 22, 16, 11, -15, 9, 9, 11, 4, 17, 29, 0, -24],
            [-43, -80, -26, -16, 24, 44, 13, -6, 11, -3, -2, 50, -4, 12, 19, 0, -16, -4, 14, -3, 12, 15, 4, -15],
            [-48, -30, -50, -21, 49, -14, 2, -17, 37, 27, -9, 41, -2, -22, 12, -10, -11, 42, 11, -8, 20, -1, 6, -4],
            [-13, -13, -30, -65, -36, 26, -6, -49, -15, 22, 6, 18, 13, -9, 34, 31, -7, 27, 10, 17, 9, 36, 9, -15],
            [-16, -43, -70, -5, 35, -29, 14, -3, 11, 54, 24, 5, 16, 13, 14, 28, 6, -27, 14, -7, -20, 9, -9, -14]
        ])

        // Two repeatable impact patterns from separate, player-confirmed Defensive Assists.
        // Each is represented by normalized spectral measurements from local gameplay.
        private static let impact48 = normalized([
            [-1, 67, 78, 46, -7, -12, 5, -10, -2, 13, 8, -3, -9, -16, -15, -9, -16, -13, -20, -19, -20, -15, -18, -12],
            [36, 75, 74, 22, -13, -5, -11, -13, 1, -3, 4, -8, 5, -11, -16, -7, -15, -16, -18, -17, -19, -15, -15, -15],
            [60, 87, 47, -4, -2, -5, -7, 4, 6, 0, -3, -9, -10, -14, -18, -9, -15, -14, -10, -18, -17, -14, -17, -18],
            [81, 81, 14, -21, -13, 6, -8, 2, -2, 5, -3, -2, -1, -16, -9, -3, -19, -10, -12, -13, -14, -21, -11, -12],
            [78, 82, 20, -9, -18, 8, -5, -1, 5, -1, -10, -6, -6, -13, -14, 1, -14, -15, -14, -3, -15, -18, -12, -20],
            [79, 77, 12, -13, -14, -18, -24, -24, -5, 4, -9, -3, -4, -15, 12, 23, -2, -7, -6, -10, -12, -14, -15, -13],
        ])
        private static let upper48 = normalized([
            [34, -26, 29, 27, 25, -3, 24, -19, -49, -38, -43, -3, 69, -28],
            [-27, 18, 27, 56, 29, 36, 54, -23, -10, -24, -48, -23, -37, -28],
            [58, -8, 32, -15, 22, 51, 49, -25, -3, -20, -33, -34, -40, -33],
            [39, -3, 47, 61, -1, 15, 40, -3, -35, -26, -40, -31, -45, -18],
            [60, -28, 38, 65, 10, -15, 25, -16, -30, -27, -38, -25, 12, -31],
            [3, -20, 39, 69, 32, 12, 41, 12, -18, -44, -46, -26, -31, -23],
        ])
        private static let impact44 = normalized([
            [37, 77, 70, 16, 1, -16, 3, -9, -4, 9, 3, 0, -8, -16, -14, -10, -17, -14, -20, -19, -20, -16, -19, -12],
            [64, 81, 51, -6, -5, -5, -12, -13, 1, 0, 3, -4, 3, -12, -15, -7, -13, -13, -17, -16, -18, -16, -15, -16],
            [88, 73, -2, -18, 4, -1, -3, 9, 15, 2, 3, -8, -10, -14, -17, -9, -16, -12, -7, -17, -16, -13, -14, -18],
            [97, 61, -26, -22, -7, 5, -10, 13, -2, 3, -9, 6, 0, -11, -7, 2, -13, -8, -11, -8, -12, -17, -13, -12],
            [96, 61, -28, -19, -15, -2, -7, -13, 2, 1, -12, 3, -2, -14, 3, 19, -8, -5, -13, -3, -10, -14, -11, -12],
            [94, 47, -15, -22, -12, -5, -22, -26, -4, 22, 16, -6, -3, 4, 22, 3, 9, -10, -6, -18, -13, -16, -22, -18],
        ])
        private static let upper44 = normalized([
            [34, -10, 28, 24, 39, -2, 32, -18, -49, -36, -47, -12, 56, -38],
            [-11, -1, 24, 53, 49, 10, 61, -24, 4, -24, -46, -25, -39, -32],
            [57, -10, 37, -14, 22, 58, 41, -24, -14, -20, -31, -34, -35, -33],
            [62, -9, 41, 59, 6, -16, 35, -4, -40, -24, -38, -31, -23, -19],
            [28, -34, 40, 64, 24, 7, 34, 17, -26, -45, -40, -30, -3, -35],
            [-9, -2, 41, 70, 44, 0, 31, 4, -11, -20, -46, -18, -40, -44],
        ])
        // This mid-band profile repeats in two distinct Assist Attack impacts in the
        // gameplay recording. The second impact was held out when selecting the template.
        private static let assistMid48 = normalized([
            [49, 21, 29, 9, -7, 69, -11, -47, -25, 7, -32, 20, -7, -34, -43],
            [66, 51, -12, -37, -38, 56, -23, -35, -4, -4, 0, 20, -25, -1, -14],
            [25, 68, -29, -35, -51, 58, -13, -25, 35, -15, 1, -15, 4, 10, -18],
            [41, 48, -19, -30, -24, 87, -14, -30, -20, -16, -10, -8, -19, 22, -8],
            [49, -24, -29, -32, 30, 47, -68, 10, -20, -24, 32, 37, -10, 7, -5],
            [18, -21, -47, -59, 45, 18, -23, 18, -33, 34, 61, -18, 15, -7, -2],
        ])
        private static let assistMid44 = normalized([
            [66, 17, 15, 10, -17, 68, -13, -42, -26, 1, -18, 20, -6, -36, -40],
            [71, 45, -11, -36, -43, 55, -26, -31, -3, -7, 2, 15, -19, 5, -19],
            [49, 56, -24, -29, -51, 63, -14, -29, 26, -17, -7, -17, -7, 11, -9],
            [41, 40, -10, -36, -43, 84, -19, -11, -16, -22, 8, -5, -13, 25, -21],
            [43, -16, -67, -16, 27, 47, -43, 25, -27, -5, 53, 4, -6, -16, -4],
            [37, 7, -79, -40, -16, -22, 42, -25, -7, 35, 46, 4, 14, -8, 13],
        ])

        private static let signatures44 = [
            Signature(frames: reference44, bands: .full, threshold: 0.90, minimumFrame: 0.54),
            Signature(frames: impact44, bands: .full, threshold: 0.88, minimumFrame: 0.62),
            Signature(frames: upper44, bands: .upper, threshold: 0.73, minimumFrame: 0.56),
            Signature(frames: assistMid44, bands: .middle, threshold: 0.72, minimumFrame: 0.49)
        ]
        private static let signatures48 = [
            Signature(frames: reference48, bands: .full, threshold: 0.90, minimumFrame: 0.54),
            Signature(frames: impact48, bands: .full, threshold: 0.88, minimumFrame: 0.62),
            Signature(frames: upper48, bands: .upper, threshold: 0.73, minimumFrame: 0.56),
            Signature(frames: assistMid48, bands: .middle, threshold: 0.72, minimumFrame: 0.49)
        ]

        private static func normalized(_ rows: [[Int]]) -> [SIMD32<Float>] {
            rows.map { row in
                var value = SIMD32<Float>.zero
                for (index, sample) in row.enumerated() { value[index] = Float(sample) }
                return value / sqrt((value * value).sum())
            }
        }
    }

    private struct Frame {
        var signature = Spectrum()
        var level: Float = 0
    }

    private static let stride = 2
    private static let windowFrames = 11
    private var history = Array(repeating: Frame(), count: Self.windowFrames)
    private var index = 0
    private var count = 0
    private var pressed: Double?
    private var lastImpact: Double?
    private var lastConfirmed = -Double.infinity
    private var mutedUntil = -Double.infinity
    private var background: Float = 0
    private var swordClash = SwordClash()
    private(set) var matchedSwordClash = false

    mutating func input(_ buttons: Set<PadButton>, at time: Double) {
        if ImmersionAssistInput.cancels(buttons) {
            reset()
            mutedUntil = time + 0.65
        } else if ImmersionAssistInput.switchesAgent(buttons), time >= mutedUntil {
            if let pressed, time - pressed < 0.05 { return }
            reset()
            pressed = time
        }
    }

    private func eligibleMatch(at time: Double) -> Match? {
        if let lastImpact {
            return (0.027...0.85).contains(time - lastImpact) ? .followUp : nil
        }
        guard let pressed, (0...0.50).contains(time - pressed) else { return nil }
        return .first
    }

    mutating func analyze(level: Float, at time: Double, sensitivity: Double,
                          bank: Bank, clash: ClashSpectrum? = nil, signature: () -> Spectrum) -> Match? {
        let eligible = eligibleMatch(at: time)
        let canConfirm = time - lastConfirmed >= 0.070
        let canHearNewClash = eligible != nil && canConfirm
        let heardClash = clash.map {
            swordClash.detect($0, at: time, sensitivity: Float(sensitivity), armed: canHearNewClash)
        } ?? false
        guard let match = eligible else {
            background += (level - background) * (level > background ? 0.012 : 0.04)
            return nil
        }
        if heardClash {
            matchedSwordClash = true
            return confirm(match, at: time)
        }
        history[index] = Frame(signature: signature(), level: level)
        index = (index + 1) % history.count
        count = min(history.count, count + 1)
        guard count == history.count else { return nil }

        var minimumLevel = Float.infinity
        var maximumLevel: Float = 0
        var rising = false
        for offset in 0..<6 {
            let frame = history[(index + offset * Self.stride) % history.count]
            if frame.level > minimumLevel * 1.16 { rising = true }
            minimumLevel = min(minimumLevel, frame.level)
            maximumLevel = max(maximumLevel, frame.level)
        }
        let sensitivity = Float(sensitivity)
        guard canConfirm, maximumLevel >= max(0.005 - 0.0025 * sensitivity, background * 1.02),
              maximumLevel >= minimumLevel * 1.14, match == .first || rising,
              bank.signatures.contains(where: { matches($0, sensitivity: sensitivity) }) else { return nil }
        matchedSwordClash = false
        return confirm(match, at: time)
    }

    private mutating func confirm(_ match: Match, at time: Double) -> Match {
        lastImpact = time
        lastConfirmed = time
        resetAudio()
        return match
    }

    private func matches(_ signature: Signature, sensitivity: Float) -> Bool {
        var score: Float = 0
        for (offset, template) in signature.frames.enumerated() {
            let frame = history[(index + offset * Self.stride) % history.count].signature
            let vector = frame[signature.bands]
            let similarity = (vector * template).sum()
            guard similarity > signature.minimumFrame else { return false }
            score += similarity
        }
        return score / Float(signature.frames.count) >= signature.threshold - 0.044 * sensitivity
    }

    mutating func resetAudio() { count = 0 }

    mutating func reset() {
        pressed = nil
        lastImpact = nil
        resetAudio()
        mutedUntil = -.infinity
    }
}
