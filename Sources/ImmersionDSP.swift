import Accelerate
import Foundation

struct ImmersionTuning: Codable, Equatable {
    var intensity = 0.58
    var left = 0.85
    var right = 0.90
    var sensitivity = 0.48
    var lowCut = 55.0
    var highCut = 7_500.0
    var attack = 5.0
    var decay = 1.0

    mutating func clamp() {
        func bounded(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        let defaults = Self()
        intensity = bounded(intensity, 0...1, defaults.intensity)
        left = bounded(left, 0...1, defaults.left)
        right = bounded(right, 0...1, defaults.right)
        sensitivity = bounded(sensitivity, 0...1, defaults.sensitivity)
        lowCut = bounded(lowCut, 40...150, defaults.lowCut)
        highCut = bounded(highCut, 3500...10_000, defaults.highCut)
        attack = bounded(attack, 0...25, defaults.attack)
        decay = bounded(decay, 0.60...1.60, defaults.decay)
    }

    var outputEnabled: Bool { intensity > 0 && (left > 0 || right > 0) }
}

enum ImmersionPreset: String, CaseIterable, Identifiable, Codable {
    case subtle = "Subtle", balanced = "Balanced", cinematic = "Cinematic", custom = "Custom"
    var id: Self { self }

    var tuning: ImmersionTuning {
        switch self {
        case .subtle: .init(intensity: 0.38, left: 0.72, right: 0.82, sensitivity: 0.35, attack: 3, decay: 0.80)
        case .balanced, .custom: .init()
        case .cinematic: .init(intensity: 0.78, left: 0.96, right: 0.90, sensitivity: 0.53, attack: 8, decay: 1.32)
        }
    }
}

struct ImmersionPulse {
    let started: Double
    let duration: Double
    let peak: SIMD2<Double>
    let attack: Double
    let hold: Double

    init(tuning: ImmersionTuning, started: Double, followUp: Bool = false) {
        self.started = started
        let duration = 0.125 * tuning.decay
        self.duration = followUp ? min(duration, 0.135) : duration
        attack = min(tuning.attack / 1000, self.duration * 0.25)
        hold = self.duration * 0.64
        peak = SIMD2(tuning.left * tuning.intensity * 0.59,
                     min(0.82, tuning.right * tuning.intensity * 1.10))
    }

    func motors(at time: Double) -> SIMD2<UInt8> {
        let age = time - started
        guard age >= 0 && age < duration else { return .zero }
        let rise = attack > 0 ? min(1, (age + 0.008) / attack) : 1
        let tail = min(1, (duration - age) / (duration - hold))
        let strength = rise * tail
        func byte(_ value: Double) -> UInt8 { UInt8((value * 15).rounded()) * 16 }
        return SIMD2(byte(strength * peak.x), byte(strength * peak.y))
    }
}

enum ImmersionAssistInput {
    static func cancels(_ buttons: Set<PadButton>) -> Bool {
        !buttons.isDisjoint(with: [.options, .share, .ps, .touchpad, .up, .down, .left, .right])
    }

    static func switchesAgent(_ buttons: Set<PadButton>) -> Bool {
        buttons.contains(.l1) || buttons.contains(.r1)
    }
}

final class ImmersionSpectrum {
    static let displayEdges: [Double] = [45, 90, 150, 240, 380, 600, 950, 1500, 2400, 3800, 6000, 9000, 12_000]
    let sampleRate: Double
    let matchBank: ImmersionParry.Bank?
    private let length: Int
    private let exponent: vDSP_Length
    private let fft: FFTSetup
    private var signal: [Float]
    private var window: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private let displayRanges: [Range<Int>]
    private let matchRanges: [Range<Int>]
    private var filled = 0

    init?(sampleRate: Double) {
        guard (32_000...192_000).contains(sampleRate) else { return nil }
        self.sampleRate = sampleRate
        let exponent: vDSP_Length = sampleRate > 100_000 ? 12 : (sampleRate > 55_000 ? 11 : 10)
        self.exponent = exponent
        let size = 1 << Int(exponent)
        length = size
        let effectiveRate = sampleRate * 1024 / Double(size)
        matchBank = ImmersionParry.Bank(effectiveRate: effectiveRate)
        guard let fft = vDSP_create_fftsetup(exponent, FFTRadix(kFFTRadix2)) else { return nil }
        self.fft = fft
        signal = Array(repeating: 0, count: size)
        window = signal
        windowed = signal
        real = Array(repeating: 0, count: size / 2)
        imag = real
        power = real
        displayRanges = zip(Self.displayEdges, Self.displayEdges.dropFirst()).map { low, high in
            Int(ceil(low * Double(size) / sampleRate))..<Int(ceil(high * Double(size) / sampleRate))
        }
        let edges = (0...24).map { 230 * pow(8800.0 / 230, Double($0) / 24) }
        matchRanges = zip(edges, edges.dropFirst()).map { low, high in
            let start = Int(ceil(low * Double(size) / sampleRate))
            let end = Int(ceil(high * Double(size) / sampleRate))
            return start..<max(start + 1, end)
        }
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    var signatureSpan: Double { Double(length / 4 * 10) / sampleRate }

    func reset() { filled = 0 }

    func append(_ samples: UnsafeBufferPointer<Float>, firstTime: Double, onFrame: (Double) -> Void) {
        guard let source = samples.baseAddress else { return }
        var offset = 0
        let hop = length / 4
        while offset < samples.count {
            let count = min(length - filled, samples.count - offset)
            signal.withUnsafeMutableBufferPointer { target in
                target.baseAddress!.advanced(by: filled).update(from: source.advanced(by: offset), count: count)
            }
            offset += count
            filled += count
            if filled == length {
                let time = firstTime + (Double(offset) - Double(length / 2)) / sampleRate
                analyze()
                onFrame(time)
                signal.withUnsafeMutableBufferPointer { target in
                    _ = memmove(target.baseAddress!, target.baseAddress!.advanced(by: hop), (length - hop) * MemoryLayout<Float>.stride)
                }
                filled = length - hop
            }
        }
    }

    private func analyze() {
        vDSP_vmul(signal, 1, window, 1, &windowed, 1, vDSP_Length(length))
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: length / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(length / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, exponent, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(length / 2))
            }
        }
    }

    func impactLevel(_ tuning: ImmersionTuning) -> Float {
        let binsPerHz = Double(length) / sampleRate
        return amplitude(Int(ceil(tuning.lowCut * binsPerHz))..<Int(ceil(tuning.highCut * binsPerHz)))
    }

    func swordClashSpectrum() -> ImmersionParry.ClashSpectrum {
        let binsPerHz = Double(length) / sampleRate
        func band(_ low: Double, _ high: Double) -> Float {
            amplitude(Int(ceil(low * binsPerHz))..<Int(ceil(high * binsPerHz)))
        }
        let treble = SIMD4(band(3500, 5000), band(5000, 7000), band(7000, 9500), band(9500, 12_500))
        let first = band(4260, 4560) / max(0.000_001, band(3650, 4960))
        let second = band(5400, 5810) / max(0.000_001, band(4950, 6350))
        return .init(treble: treble, lower: band(500, 1300), resonances: SIMD2(first, second))
    }

    func parrySignature() -> ImmersionParry.Spectrum {
        var amplitudes = SIMD32<Float>.zero
        for (index, range) in matchRanges.enumerated() { amplitudes[index] = amplitude(range) }
        return .init(full: normalized(amplitudes, bands: 0..<24, compression: 0.13),
                     middle: normalized(amplitudes, bands: 4..<19, compression: 0.17),
                     upper: normalized(amplitudes, bands: 10..<24, compression: 0.17))
    }

    private func normalized(_ amplitude: SIMD32<Float>, bands: Range<Int>, compression: Float) -> SIMD32<Float> {
        var peak: Float = 0
        for band in bands { peak = max(peak, amplitude[band]) }
        let floor = peak * compression
        guard floor > 0.000_001 else { return .zero }
        var values = SIMD32<Float>.zero
        for (index, band) in bands.enumerated() { values[index] = log1pf(amplitude[band] / floor) }
        let mean = values.sum() / Float(bands.count)
        for index in 0..<bands.count { values[index] -= mean }
        let norm = sqrt((values * values).sum())
        return norm > 0 ? values / norm : .zero
    }

    func display() -> [Float] {
        displayRanges.map { range in
            let db = 20 * log10f(max(0.000_01, amplitude(range)))
            return min(1, max(0, (db + 67) / 52))
        }
    }

    private func amplitude(_ range: Range<Int>) -> Float {
        guard !range.isEmpty else { return 0 }
        var total: Float = 0
        power.withUnsafeBufferPointer {
            vDSP_sve($0.baseAddress!.advanced(by: range.lowerBound), 1, &total, vDSP_Length(range.count))
        }
        return total.isFinite ? sqrt(max(0, total)) / Float(length) : 0
    }
}
