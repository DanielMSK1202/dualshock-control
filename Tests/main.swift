import Foundation

let short: [UInt8] = [0x01, 128, 255, 0, 128, 0x21, 0x30, 0x03, 128, 255]
let basic = DS4Report.input(short, id: 0x01)!
precondition(basic.sticks == [0, 1, -1, 0])
precondition(basic.triggers == [128.0 / 255, 1])
precondition(basic.buttons == [.cross, .share, .options, .ps, .touchpad, .up, .right])
precondition(basic.active && basic.battery == nil && basic.gyro == nil && basic.touches == nil)
precondition(DS4Report.input(Array(short.dropLast()), id: 0x01) == nil)
precondition(DS4Report.input(short, id: 0x11) == nil)

var full = [UInt8](repeating: 0, count: 78)
full[0] = 0x11
full.replaceSubrange(3..<12, with: short.dropFirst())
full[15] = 0xfc
full[16] = 0xff
full[17] = 0x34
full[18] = 0x12
full[32] = 0x17
full[35] = 2
full[37] = 0x80
full[41] = 0x80
full[46] = 5
full[47] = 0x7f
full[48] = 0xd7
full[49] = 0x3a
full[50] = 0x80
let extended = DS4Report.input(full, id: 0x11)!
precondition(extended.buttons == basic.buttons)
precondition(extended.battery == 75 && extended.cable)
precondition(extended.gyro == [-4, 4660, 0])
precondition(extended.touches == [.init(id: 5, x: 1919, y: 941)])
full[32] = 0x1b
precondition(DS4Report.input(full, id: 0x11)?.battery == 100)
full[32] = 0x1f
precondition(DS4Report.input(full, id: 0x11)?.battery == nil)
full[35] = 0
precondition(DS4Report.input(full, id: 0x11)?.touches == nil)

let light = DS4Report.output(rgb: (206, 25, 98))
precondition(light.count == 78 && light[0] == 0x11 && light[3] == 0x03 && light[2] == 0)
precondition(Array(light[6...10]) == [0, 0, 206, 25, 98])
precondition(Array(light.suffix(4)) == [0x14, 0x40, 0x9d, 0x46])
precondition(!DS4Report.validCRC(light))
var hold = PSButtonHold()
precondition(!hold.update(pressed: true, at: 0))
precondition(!hold.update(pressed: true, at: 0.3))
precondition(!hold.update(pressed: false, at: 0.4))
for tick in 0..<12 { precondition(!hold.update(pressed: true, at: 0.5 + Double(tick) / 4)) }
precondition(hold.update(pressed: true, at: 3.5))
precondition(!hold.update(pressed: true, at: 3.75))
precondition(!hold.update(pressed: false, at: 4))
precondition(!hold.update(pressed: true, at: 4.25))
precondition(!hold.update(pressed: true, at: 7.25))
precondition(!hold.update(pressed: false, at: 7.5))
print("DS4 protocol and PS hold checks passed")

var fusion = MotionFusion()
let bias = SIMD3<Float>(0.02, -0.01, 0.03)
let gravity = SIMD3<Float>(0, -2.1, 0)
for index in 0..<30 {
    fusion.update(rate: bias, acceleration: gravity, time: Double(index) / 100)
}
precondition(fusion.calibrated && abs(fusion.orientation.real - 1) < 0.0001)
for index in 30..<130 {
    fusion.update(rate: bias + SIMD3(0, 1, 0), acceleration: index < 80 ? gravity : .zero,
                  time: Double(index) / 100)
}
precondition(abs(fusion.orientation.angle - 1) < 0.01)
let previousPose = fusion.orientation
fusion.update(rate: bias + SIMD3(0, 1, 0), acceleration: gravity, time: 3)
precondition(fusion.orientation == previousPose)
print("Motion calibration, rotation, and dropped-sample checks passed")

let descriptor = Data([
    0x05, 1, 0x09, 5, 0xa1, 1, 0x85, 0x11, 0x75, 8, 0x95, 2, 0x15, 0x80, 0x25, 0x7f, 0x09, 0x30, 0x81, 2,
    0xa4, 0x05, 9, 0x75, 1, 0x95, 3, 0x15, 0, 0x25, 0xff, 0x19, 1, 0x29, 3, 0x81, 2, 0xb4,
    0x81, 1, 0x91, 2, 0x85, 0x05, 0xb1, 2, 0xc0
])
let layout = try HIDReportLayout(descriptor)
precondition(layout.fields.map(\.offset) == [0, 16, 19, 0, 0])
precondition(layout.fields[1].usages == ["min 0x09/0x01", "max 0x09/0x03"])
precondition(layout.fields[2].usagePage == 1 && layout.fields[2].usages.isEmpty)
precondition(layout.fields[0].collections == ["0x01/0x05"] && layout.fields[0].logicalMin == -128)
precondition(layout.fields[1].logicalMax == 255 && layout.fields[2].logicalMax == 127)
precondition(layout.bits[.init(kind: .input, id: 0x11)] == 35)
precondition(layout.bits[.init(kind: .output, id: 0x11)] == 16)
precondition(layout.bits[.init(kind: .feature, id: 0x05)] == 16)
precondition((try? HIDReportLayout(descriptor.dropLast())) == nil)
precondition((try? HIDReportLayout(Data([0xfe, 0x80]))) == nil)

var firmware = [UInt8](repeating: 0, count: 49)
firmware[0] = 0xa3
firmware[35] = 0x34
firmware[36] = 0x12
firmware[41] = 0x78
firmware[42] = 0x56
precondition(DS4Feature.firmware.decode(firmware) == ["Hardware revision 0x1234", "Firmware version 0x5678"])
var calibration = [UInt8](repeating: 0, count: 41)
calibration[0] = 0x05
calibration[1] = 0xfe
calibration[2] = 0xff
let calibrationCRC = DS4Report.checksum(calibration.prefix(37), seed: 0xa3)
for index in 0..<4 { calibration[37 + index] = UInt8(truncatingIfNeeded: calibrationCRC >> (8 * index)) }
precondition(DS4Feature.calibration.decode(calibration)[1].contains("bias -2"))
calibration[5] ^= 1
precondition(DS4Feature.calibration.decode(calibration) == ["Invalid response · calibration CRC mismatch."])
print("HID descriptor and read-only Feature report checks passed")

var timing = HIDTiming()
for (index, sample) in [8.000, 8.004, 8.012, 8.016].enumerated() {
    timing.record(at: sample, id: index == 0 ? 1 : 17)
}
let snapshot = timing.snapshot(now: 8.100)
precondition(snapshot.active && snapshot.count == 4 && snapshot.ids == [1, 17])
precondition(abs(snapshot.rate! - 187.5) < 0.0001)
precondition(abs(snapshot.median! - 4) < 0.0001 && abs(snapshot.p95! - 7.6) < 0.0001)
precondition(abs(snapshot.jitter! - sqrt(32.0 / 9)) < 0.0001)
precondition(snapshot.buckets.last?.count == 4 && snapshot.buckets.last?.intervalCount == 3)
precondition(!timing.snapshot(now: 10).active && timing.snapshot(now: 19).count == 0)
for index in 0..<20_000 { timing.record(at: 20 + Double(index) / 1000, id: 17) }
let wrapped = timing.snapshot(now: 39.9995)
precondition(wrapped.count == 10_000 && abs(wrapped.rate! - 1_000) < 0.0001)
timing.reset()
precondition(timing.snapshot(now: 8.1).count == 0)
print("HID timestamp, interval, percentiles, and ring buffer checks passed")

let rumble = DS4Report.motorOutput(left: 0x91, right: 0x42)
precondition(rumble.count == 78 && rumble[3] == 0x01)
precondition(Array(rumble[6...10]) == [0x42, 0x91, 0, 0, 0])
let rumbleCRC = DS4Report.checksum(rumble.prefix(74), seed: 0xa2)
precondition(rumble.suffix(4).enumerated().allSatisfy { offset, byte in
    byte == UInt8(truncatingIfNeeded: rumbleCRC >> (offset * 8))
})
let ledOnly = DS4Report.lightOutput(rgb: (11, 22, 33))
precondition(ledOnly[3] == 0x02 && Array(ledOnly[6...10]) == [0, 0, 11, 22, 33])

var tuned = ImmersionPreset.balanced.tuning
tuned.intensity = .nan
tuned.attack = -6
tuned.highCut = .infinity
tuned.clamp()
precondition(tuned.intensity == 0.58 && tuned.attack == 0 && tuned.highCut == 7500)
let subtle = ImmersionPreset.subtle.tuning
let pulse = ImmersionPulse(tuning: subtle, started: 5)
precondition(abs(pulse.duration - 0.1) < 0.0001)
precondition(pulse.motors(at: 5) == SIMD2(32, 80) && pulse.motors(at: 5.05) == SIMD2(32, 80) && pulse.motors(at: 5.11) == .zero)
var silent = tuned
silent.intensity = 0
precondition(ImmersionPulse(tuning: silent, started: 0).motors(at: 0) == .zero)

let bank = ImmersionParry.Bank(effectiveRate: 48_000)!
let templates = bank.signatures[0].frames
func match(_ matcher: inout ImmersionParry, start: Double, matching: Bool = true) -> [ImmersionParry.Match] {
    var matches: [ImmersionParry.Match] = []
    for index in 0..<11 {
        let signature = templates[index / 2] * (matching ? 1 : -1)
        let hit = matcher.analyze(level: 0.01 + Float(index) * 0.001,
                                  at: start + Double(index) * 0.00533, sensitivity: 0.48,
                                  bank: bank) { .init(full: signature) }
        if let hit { matches.append(hit) }
    }
    return matches
}
var parry = ImmersionParry()
precondition(match(&parry, start: 1).isEmpty)
parry.input([.square, .cross], at: 2)
precondition(match(&parry, start: 2.02).isEmpty)
parry.input([.r1], at: 3)
precondition(match(&parry, start: 3.02, matching: false).isEmpty)
precondition(match(&parry, start: 3.12) == [.first])
precondition(match(&parry, start: 3.20, matching: false).isEmpty)
precondition(match(&parry, start: 3.29) == [.followUp])
precondition(match(&parry, start: 3.49) == [.followUp])
precondition(match(&parry, start: 3.69) == [.followUp])
precondition(match(&parry, start: 3.89) == [.followUp])
parry.input([.l1], at: 4)
precondition(match(&parry, start: 4.55).isEmpty)
parry.input([.r1, .options], at: 5)
precondition(match(&parry, start: 5.10).isEmpty)
parry.input([.l1], at: 6)
precondition(match(&parry, start: 5.80).isEmpty)
precondition(match(&parry, start: 6.10) == [.first])
precondition(match(&parry, start: 7.10).isEmpty)
parry.input([.r1], at: 8)
precondition(match(&parry, start: 8.10) == [.first])
parry.input([.options], at: 8.20)
precondition(match(&parry, start: 8.30).isEmpty)
var extendedAssist = ImmersionParry()
extendedAssist.input([.r1], at: 10)
precondition(match(&extendedAssist, start: 10.08) == [.first])
for hit in 1...6 {
    precondition(match(&extendedAssist, start: 10.08 + 0.30 * Double(hit)) == [.followUp])
}
precondition(match(&extendedAssist, start: 12.80).isEmpty)
var long = tuned
long.decay = 1.60
precondition(ImmersionPulse(tuning: long, started: 0, followUp: true).duration == 0.135)

let ambientClash = ImmersionParry.ClashSpectrum(treble: SIMD4(0.015, 0.016, 0.014, 0.010),
                                                lower: 0.035, resonances: SIMD2(0.40, 0.41))
let metallicClash = ImmersionParry.ClashSpectrum(treble: SIMD4(0.060, 0.059, 0.045, 0.052),
                                                 lower: 0.035, resonances: SIMD2(0.54, 0.62))
let warningClash = ImmersionParry.ClashSpectrum(treble: metallicClash.treble,
                                                lower: 0.125, resonances: metallicClash.resonances)
var clashParry = ImmersionParry()
for index in 0..<20 {
    precondition(clashParry.analyze(level: 0.02, at: Double(index) / 200, sensitivity: 0.65,
                                   bank: bank, clash: ambientClash) { .init() } == nil)
}
precondition(clashParry.analyze(level: 0.06, at: 0.10, sensitivity: 0.65,
                               bank: bank, clash: metallicClash) { .init() } == nil)
clashParry.input([.r1], at: 0.105)
precondition(clashParry.analyze(level: 0.06, at: 0.11, sensitivity: 0.65,
                               bank: bank, clash: warningClash) { .init() } == nil)
precondition(clashParry.analyze(level: 0.06, at: 0.12, sensitivity: 0.65,
                               bank: bank, clash: metallicClash) { .init() } == .first)
precondition(clashParry.matchedSwordClash)
for index in 25...40 {
    precondition(clashParry.analyze(level: 0.06, at: Double(index) / 200, sensitivity: 0.65,
                                   bank: bank, clash: metallicClash) { .init() } == nil)
}
for index in 41...44 {
    precondition(clashParry.analyze(level: 0.02, at: Double(index) / 200, sensitivity: 0.65,
                                   bank: bank, clash: ambientClash) { .init() } == nil)
}
let nextClash = ImmersionParry.ClashSpectrum(treble: metallicClash.treble * 1.5,
                                             lower: metallicClash.lower,
                                             resonances: metallicClash.resonances)
precondition(clashParry.analyze(level: 0.08, at: 0.225, sensitivity: 0.65,
                               bank: bank, clash: nextClash) { .init() } == .followUp)

var rapidClash = ImmersionParry()
rapidClash.input([.l1], at: 1)
for index in 0...5 {
    _ = rapidClash.analyze(level: 0.02, at: 1 + Double(index) / 200, sensitivity: 0.65,
                           bank: bank, clash: ambientClash) { .init() }
}
precondition(rapidClash.analyze(level: 0.06, at: 1.03, sensitivity: 0.65,
                               bank: bank, clash: metallicClash) { .init() } == .first)
for index in 7...20 {
    _ = rapidClash.analyze(level: 0.02, at: 1 + Double(index) / 200, sensitivity: 0.65,
                           bank: bank, clash: ambientClash) { .init() }
}
precondition(rapidClash.analyze(level: 0.06, at: 1.105, sensitivity: 0.65,
                               bank: bank, clash: metallicClash) { .init() } == .followUp)

let spectrumAnalyzer = ImmersionSpectrum(sampleRate: 48_000)!
let tone = (0..<2048).map { 0.18 * sin(Float($0) * 2 * .pi * 100 / 48_000) }
var spectralFrames = 0
tone.withUnsafeBufferPointer { signal in
    spectrumAnalyzer.append(signal, firstTime: 3) { time in
        precondition(time >= 3 && time < 3.05)
        precondition(spectrumAnalyzer.impactLevel(tuned) > 0.02)
        spectralFrames += 1
    }
}
precondition(spectralFrames == 5)
precondition(spectrumAnalyzer.display().max()! > 0.40)
spectrumAnalyzer.reset()
var highPass = tuned
highPass.lowCut = 150
tone.withUnsafeBufferPointer {
    spectrumAnalyzer.append($0, firstTime: 4) { _ in
        precondition(spectrumAnalyzer.impactLevel(highPass) < 0.012)
    }
}
precondition(ImmersionSpectrum(sampleRate: 44_100)?.matchBank == .rate44)
precondition(ImmersionSpectrum(sampleRate: 96_000)?.matchBank == .rate48)
precondition(ImmersionSpectrum(sampleRate: 32_000)?.matchBank == nil)
print("Immersion motor packets, pulse bounds, parry gates, and vDSP checks passed")

precondition(DS4Report.cursorHat(short, id: 0x01) == 1)
var wired = short + [UInt8](repeating: 0, count: 54)
wired[5] = 0x28
precondition(DS4Report.cursorHat(wired, id: 0x01) == 8)
precondition(DS4Report.cursorHat(Array(wired.dropLast()), id: 0x01) == nil)
var extendedHat = [UInt8](repeating: 0, count: 78)
extendedHat[0] = 0x11
extendedHat[7] = 0x16
let hatCRC = DS4Report.checksum(extendedHat.prefix(74), seed: 0xa1)
for index in 0..<4 { extendedHat[74 + index] = UInt8(truncatingIfNeeded: hatCRC >> (index * 8)) }
precondition(DS4Report.cursorHat(extendedHat, id: 0x11) == 6)
extendedHat[7] ^= 1
precondition(DS4Report.cursorHat(extendedHat, id: 0x11) == nil)
precondition(DPadCursor.vector(for: 8) == .zero)
precondition(DPadCursor.vector(for: 0).y == -1)
precondition(DPadCursor.vector(for: 2).x == 1)
precondition(abs(hypot(DPadCursor.vector(for: 5).x, DPadCursor.vector(for: 5).y) - 1) < 0.001)
