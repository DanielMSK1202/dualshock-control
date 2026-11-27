import Foundation

struct HIDReportLayout {
    enum Kind: UInt8, CaseIterable {
        case input = 8, output = 9, feature = 11
        var name: String {
            switch self {
            case .input: "Input"
            case .output: "Output"
            case .feature: "Feature"
            }
        }
    }

    struct Report: Hashable {
        let kind: Kind
        let id: UInt8
    }

    struct Field: Identifiable {
        let id: Int
        let report: Report
        let offset: Int
        let size: Int
        let count: Int
        let flags: UInt32
        let usagePage: UInt32
        let usages: [String]
        let collections: [String]
        let logicalMin: Int64?
        let logicalMax: Int64?
    }

    struct Invalid: Error, CustomStringConvertible {
        let description: String
    }

    private struct Globals {
        var page: UInt32 = 0
        var id: UInt8 = 0
        var size = 0
        var count = 0
        var logicalMin: Int64?
        var logicalMax: Int64?
    }

    let fields: [Field]
    let bits: [Report: Int]

    init(_ data: Data) throws {
        let bytes = Array(data)
        guard !bytes.isEmpty else { throw Invalid(description: "Descriptor is empty.") }
        var globals = Globals()
        var stack: [Globals] = []
        var usages: [String] = []
        var collections: [String] = []
        var offsets: [Report: Int] = [:]
        var fields: [Field] = []
        var i = 0

        while i < bytes.count {
            let start = i
            let header = bytes[i]
            i += 1
            if header == 0xfe {
                guard i + 2 <= bytes.count, i + 2 + Int(bytes[i]) <= bytes.count else {
                    throw Invalid(description: "Truncated long item at byte \(start).")
                }
                i += 2 + Int(bytes[i])
                continue
            }
            let code = Int(header & 3)
            let size = code == 3 ? 4 : code
            guard i + size <= bytes.count else {
                throw Invalid(description: "Truncated short item at byte \(start).")
            }
            var value: UInt32 = 0
            for j in 0..<size { value |= UInt32(bytes[i + j]) << (8 * j) }
            let shift = 32 - 8 * size
            let signed = size == 0 ? 0 : Int64(Int32(bitPattern: value << shift) >> shift)
            i += size
            let tag = header >> 4
            switch (header >> 2) & 3 {
            case 0:
                if let kind = Kind(rawValue: tag) {
                    let report = Report(kind: kind, id: globals.id)
                    let offset = offsets[report, default: 0]
                    let (length, multiplicationOverflow) = globals.size.multipliedReportingOverflow(by: globals.count)
                    let (end, additionOverflow) = offset.addingReportingOverflow(length)
                    guard !multiplicationOverflow, !additionOverflow, end <= 8 * 1024 * 1024 else {
                        throw Invalid(description: "Out-of-range report length at byte \(start).")
                    }
                    fields.append(Field(id: start, report: report, offset: offset, size: globals.size,
                                        count: globals.count, flags: value, usagePage: globals.page, usages: usages,
                                        collections: collections, logicalMin: globals.logicalMin,
                                        logicalMax: globals.logicalMax))
                    offsets[report] = end
                } else if tag == 10 {
                    collections.append(usages.first ?? String(format: "type 0x%02X", value))
                } else if tag == 12 {
                    guard collections.popLast() != nil else {
                        throw Invalid(description: "Unexpected end of collection at byte \(start).")
                    }
                }
                usages.removeAll()
            case 1:
                switch tag {
                case 0: globals.page = value
                case 1: globals.logicalMin = signed
                case 2: globals.logicalMax = (globals.logicalMin ?? 0) < 0 ? signed : Int64(value)
                case 7: globals.size = Int(value)
                case 8:
                    guard (1...255).contains(value) else {
                        throw Invalid(description: "Invalid report ID at byte \(start).")
                    }
                    globals.id = UInt8(value)
                case 9: globals.count = Int(value)
                case 10: stack.append(globals)
                case 11:
                    guard let previous = stack.popLast() else {
                        throw Invalid(description: "Unexpected global pop at byte \(start).")
                    }
                    globals = previous
                default: break
                }
            case 2:
                if (0...2).contains(tag) {
                    let page = size == 4 ? value >> 16 : globals.page
                    let usage = value & 0xffff
                    let label = String(format: "0x%02X/0x%02X", page, usage)
                    usages.append(tag == 0 ? label : "\(tag == 1 ? "min" : "max") \(label)")
                }
            default: break
            }
        }
        guard collections.isEmpty, stack.isEmpty, !fields.isEmpty,
              !offsets.keys.contains(where: { $0.id == 0 }) || offsets.keys.allSatisfy({ $0.id == 0 }) else {
            throw Invalid(description: "Descriptor has incomplete collections or inconsistent reports.")
        }
        self.fields = fields
        bits = offsets
    }
}

enum DS4Feature: Int, CaseIterable, Identifiable {
    case firmware = 0xa3
    case calibration = 0x05

    var id: Int { rawValue }
    var size: Int { self == .firmware ? 49 : 41 }
    var title: String {
        self == .firmware ? "Hardware and firmware · 0xA3" : "Factory motion calibration · 0x05"
    }

    // Layouts are documented by Linux hid-playstation. The firmware report carries no CRC.
    func decode(_ report: [UInt8]) -> [String] {
        guard report.count == size, report.first == UInt8(rawValue) else {
            return ["Invalid response · expected ID \(String(format: "0x%02X", rawValue)) and \(size) bytes, received \(report.count) bytes."]
        }
        func word(_ offset: Int) -> UInt16 {
            UInt16(report[offset]) | UInt16(report[offset + 1]) << 8
        }
        func signed(_ offset: Int) -> Int { Int(Int16(bitPattern: word(offset))) }
        switch self {
        case .firmware:
            return [String(format: "Hardware revision 0x%04X", word(35)),
                    String(format: "Firmware version 0x%04X", word(41))]
        case .calibration:
            let crc = DS4Report.checksum(report.prefix(37), seed: 0xa3)
            guard (0..<4).allSatisfy({ report[37 + $0] == UInt8(truncatingIfNeeded: crc >> ($0 * 8)) }) else {
                return ["Invalid response · calibration CRC mismatch."]
            }
            var lines = ["CRC verified · raw factory values"]
            for (axis, name) in ["Pitch", "Yaw", "Roll"].enumerated() {
                lines.append("\(name) gyro  bias \(signed(1 + 2 * axis))   +ref \(signed(7 + 2 * axis))   −ref \(signed(13 + 2 * axis))")
            }
            lines.append("Gyro speed references  \(signed(19)) / \(signed(21))")
            for (axis, name) in ["X", "Y", "Z"].enumerated() {
                lines.append("\(name) accel  +ref \(signed(23 + 4 * axis))   −ref \(signed(25 + 4 * axis))")
            }
            return lines
        }
    }
}
