import Foundation

enum PadButton: String, CaseIterable {
    case square = "Square", cross = "Cross", circle = "Circle", triangle = "Triangle"
    case l1 = "L1", r1 = "R1", l2 = "L2", r2 = "R2", share = "Share", options = "Options"
    case l3 = "L3", r3 = "R3", ps = "PS", touchpad = "Touchpad click"
    case up = "↑", right = "→", down = "↓", left = "←"
}

struct PadInput: Equatable {
    struct Touch: Equatable, Identifiable {
        let id: Int
        let x: Int
        let y: Int
    }

    let sticks: [Double]
    let triggers: [Double]
    let buttons: Set<PadButton>
    let battery: Int?
    let cable: Bool
    let gyro: [Int]?
    let accelerometer: SIMD3<Float>?
    let touches: [Touch]?

    var active: Bool {
        !buttons.isEmpty || sticks.contains { abs($0) > 0.18 }
            || triggers.contains { $0 > 0.08 } || touches?.isEmpty == false
    }
}

enum DS4Report {
    static func checksum(_ bytes: some Sequence<UInt8>, seed: UInt8) -> UInt32 {
        var crc = UInt32.max ^ UInt32(seed)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
        }
        return ~crc
    }

    static func output(rgb: (UInt8, UInt8, UInt8)) -> [UInt8] {
        output(mask: 0x03, rgb: rgb)
    }

    static func lightOutput(rgb: (UInt8, UInt8, UInt8)) -> [UInt8] {
        output(mask: 0x02, rgb: rgb)
    }

    static func motorOutput(left: UInt8, right: UInt8) -> [UInt8] {
        output(mask: 0x01, left: left, right: right)
    }

    private static func output(mask: UInt8, rgb: (UInt8, UInt8, UInt8) = (0, 0, 0),
                               left: UInt8 = 0, right: UInt8 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 78)
        bytes[0] = 0x11
        bytes[1] = 0xc0
        bytes[3] = mask
        (bytes[6], bytes[7]) = (right, left)
        (bytes[8], bytes[9], bytes[10]) = rgb
        let crc = checksum(bytes.prefix(74), seed: 0xa2)
        for i in 0..<4 { bytes[74 + i] = UInt8(truncatingIfNeeded: crc >> (i * 8)) }
        return bytes
    }

    static func validCRC(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 78 else { return false }
        let crc = checksum(bytes.prefix(74), seed: 0xa1)
        return (0..<4).allSatisfy { bytes[74 + $0] == UInt8(truncatingIfNeeded: crc >> ($0 * 8)) }
    }

    static func cursorHat(_ bytes: [UInt8], id: UInt32) -> UInt8? {
        if id == 0x01, bytes.first == 0x01, bytes.count == 10 || bytes.count == 64 {
            return bytes[5] & 15
        }
        if id == 0x11, bytes.first == 0x11, validCRC(bytes) {
            return bytes[7] & 15
        }
        return nil
    }

    static func input(_ bytes: [UInt8], id: UInt32) -> PadInput? {
        let full = id == 0x11 && bytes.count == 78
        guard (full || (id == 0x01 && bytes.count == 10)), bytes.first == UInt8(id) else { return nil }
        let start = full ? 3 : 1
        let body = bytes.dropFirst(start)
        let rawButtons = UInt16(body[start + 4] >> 4)
            | (UInt16(body[start + 5]) << 4) | (UInt16(body[start + 6] & 3) << 12)
        var buttons = Set(PadButton.allCases.prefix(14).enumerated().compactMap { i, button in
            rawButtons & (1 << i) == 0 ? nil : button
        })
        let directions: [[PadButton]] = [[.up], [.up, .right], [.right], [.right, .down],
                                          [.down], [.down, .left], [.left], [.left, .up]]
        let hat = Int(body[start + 4] & 15)
        if hat < directions.count { buttons.formUnion(directions[hat]) }

        var battery: Int?
        var cable = false
        var gyro: [Int]?
        var accelerometer: SIMD3<Float>?
        var touches: [PadInput.Touch]?
        if full {
            cable = bytes[32] & 0x10 != 0
            let level = Int(bytes[32] & 0x0f)
            if level <= 10 { battery = min(level * 10 + 5, 100) }
            if cable && level == 11 { battery = 100 }
            func signedWord(_ i: Int) -> Int {
                Int(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8))
            }
            gyro = [15, 17, 19].map(signedWord)
            accelerometer = SIMD3(Float(signedWord(21)), Float(signedWord(23)), Float(signedWord(25)))
            // Use the last sample in the batch. A zero batch has no touch update.
            if (1...4).contains(bytes[35]) {
                let offset = 9 * (Int(bytes[35]) - 1)
                touches = [37 + offset, 41 + offset].compactMap { i in
                    guard bytes[i] & 0x80 == 0 else { return nil }
                    let x = Int(bytes[i + 1]) | Int(bytes[i + 2] & 15) << 8
                    let y = Int(bytes[i + 2] >> 4) | Int(bytes[i + 3]) << 4
                    guard x < 1920 && y < 942 else { return nil }
                    return PadInput.Touch(id: Int(bytes[i] & 127), x: x, y: y)
                }
            }
        }
        return PadInput(
            sticks: body.prefix(4).map { max(-1, Double(Int($0) - 128) / 127) },
            triggers: [7, 8].map { Double(body[start + $0]) / 255 },
            buttons: buttons, battery: battery, cable: cable, gyro: gyro, accelerometer: accelerometer, touches: touches
        )
    }
}
