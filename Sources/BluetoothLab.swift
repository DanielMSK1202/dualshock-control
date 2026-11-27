import Charts
import SwiftUI

struct BluetoothLab: View {
    private enum Section: String, CaseIterable {
        case performance = "Performance", reports = "HID reports", compatibility = "Compatibility"
    }

    @ObservedObject var controller: Controller
    private var section = State(initialValue: Section.performance)

    private let blue = Color(red: 0.61, green: 0.74, blue: 1)
    private let mint = Color(red: 0.46, green: 0.87, blue: 0.76)
    private let surface = Color(red: 0.073, green: 0.088, blue: 0.112)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Lab section", selection: section.projectedValue) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 330)
                Spacer()
                Label(controller.connected ? "DualShock 4 · Bluetooth" : "Controller disconnected",
                      systemImage: controller.connected ? "circle.fill" : "circle")
                    .foregroundStyle(controller.connected ? mint : Color.secondary)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 15)
            Divider()
            ScrollView {
                Group {
                    switch section.wrappedValue {
                    case .performance:
                        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                            performance(controller.timingSnapshot())
                        }
                    case .reports:
                        reports
                    case .compatibility:
                        compatibility
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        }
        .background(Color(red: 0.045, green: 0.057, blue: 0.077))
        .preferredColorScheme(.dark)
        .tint(blue)
    }

    private func performance(_ sample: HIDTiming.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text("Bluetooth report timing").font(.title2.weight(.semibold))
                Spacer()
                let ids = sample.ids.map { String(format: "0x%02X", $0) }.joined(separator: " / ")
                Text(sample.active ? "\(sample.count.formatted()) reports · \(ids)" :
                        (controller.connected ? "Waiting for HID reports" : "Connect over Bluetooth to begin"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                metric("Report rate", sample.active ? sample.rate : nil, "Hz", blue, precision: 1)
                metric("Median interval", sample.median, "ms", mint)
                metric("95th percentile", sample.p95, "ms", mint)
                metric("Jitter (std. dev.)", sample.jitter, "ms", mint)
                metric("Longest interval", sample.peak, "ms", mint)
            }
            .padding(14)
            .background(surface, in: RoundedRectangle(cornerRadius: 8))

            graph("Report rate", subtitle: "Reports per 250 ms, shown in Hz") {
                Chart(sample.buckets.filter { $0.count > 0 }) { bucket in
                    RectangleMark(xStart: .value("Start", bucket.time - 0.105), xEnd: .value("End", bucket.time + 0.105),
                                  yStart: .value("Baseline", 0.0),
                                  yEnd: .value("Rate (Hz)", Double(bucket.count) / HIDTiming.bucketWidth))
                        .foregroundStyle(blue.opacity(0.9))
                }
                .chartYScale(domain: 0...max(10, (Double(sample.buckets.map(\.count).max() ?? 0) / HIDTiming.bucketWidth * 1.12).rounded(.up)))
                .accessibilityLabel("Bluetooth report rate in hertz")
                .accessibilityValue(number(sample.active ? sample.rate : nil, precision: 1))
            }
            graph("Report intervals", subtitle: "Mean and min–max per 250 ms · milliseconds") {
                Chart(sample.buckets.filter { $0.intervalCount > 0 }) { bucket in
                    RuleMark(x: .value("Time", bucket.time), yStart: .value("Minimum (ms)", bucket.low),
                             yEnd: .value("Maximum (ms)", bucket.high))
                        .foregroundStyle(mint.opacity(0.48))
                    PointMark(x: .value("Time", bucket.time), y: .value("Mean (ms)", bucket.interval))
                        .symbolSize(18)
                        .foregroundStyle(mint)
                }
                .chartYScale(domain: 0...max(2, (sample.peak ?? 0) * 1.12))
                .accessibilityLabel("Bluetooth report intervals in milliseconds")
                .accessibilityValue("Median \(number(sample.median)), longest \(number(sample.peak))")
            }
            Text("Rolling 10 seconds of timestamped macOS HID arrivals. Independent of 3D rendering FPS. Jitter is the standard deviation of consecutive report intervals.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func number(_ value: Double?, precision: Int = 2) -> String {
        value?.formatted(.number.precision(.fractionLength(precision))) ?? "—"
    }

    private func metric(_ title: String, _ value: Double?, _ unit: String, _ color: Color, precision: Int = 2) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text("\(number(value, precision: precision)) \(unit)")
                .font(.system(.title3, design: .monospaced).weight(.medium))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func graph<Content: View>(_ title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            content()
                .chartXScale(domain: -HIDTiming.window...0)
                .chartXAxis {
                    AxisMarks(values: [-10.0, -8, -6, -4, -2, 0]) { value in
                        AxisGridLine()
                        AxisValueLabel(anchor: value.as(Double.self) == 0 ? .topTrailing : .topLeading,
                                       collisionResolution: .disabled) {
                            if let time = value.as(Double.self) { Text(time == 0 ? "Now" : "−\(Int(-time)) s") }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4))
                }
                .frame(height: 128)
        }
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private var reports: some View {
        VStack(alignment: .leading, spacing: 20) {
            Group {
                Text("HID report descriptor").font(.title2.weight(.semibold))
                if let bytes = controller.hidDescriptor {
                    descriptor(bytes)
                } else {
                    Text(controller.connected ? "macOS did not expose a descriptor for this device." :
                            "Connect the controller over Bluetooth to see its descriptor.")
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text("Read-only feature reports").font(.title2.weight(.semibold))
                Spacer()
                if controller.readingFeatures {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Reading HID Feature Reports")
                }
                Button("Read feature reports", systemImage: "arrow.down.circle") { controller.readFeatures() }
                    .disabled(!controller.connected || controller.readingFeatures || controller.disconnecting)
            }
            Text("The app uses a Feature GET to request extended input. Factory values are displayed for inspection.")
                .foregroundStyle(.secondary)
            ForEach(DS4Feature.allCases) { feature in
                VStack(alignment: .leading, spacing: 6) {
                    Text(feature.title).font(.headline)
                    ForEach(controller.featureResults[feature] ?? ["Awaiting a read."], id: \.self) { line in
                        Text(line).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(surface, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    @ViewBuilder
    private func descriptor(_ bytes: Data) -> some View {
        if let layout = try? HIDReportLayout(bytes) {
            Text("\(bytes.count) descriptor bytes · \(layout.bits.count) reports · \(layout.fields.count) fields")
                .foregroundStyle(.secondary)
            ForEach(HIDReportLayout.Kind.allCases, id: \.self) { kind in
                let reports = layout.bits.keys.filter { $0.kind == kind }.sorted { $0.id < $1.id }
                if !reports.isEmpty {
                    DisclosureGroup(kind.name + " reports (\(reports.count))") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(reports, id: \.self) { report in
                                let bitCount = layout.bits[report, default: 0]
                                let fields = layout.fields.filter { $0.report == report }
                                DisclosureGroup(String(format: "0x%02X", report.id)
                                                + "   \((bitCount + 7) / 8 + (report.id == 0 ? 0 : 1)) B   \(fields.count) fields") {
                                    ForEach(fields) { field in
                                        let flags = String(format: "0x%02X", field.flags)
                                        let page = String(format: "0x%02X", field.usagePage)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("Bit \(field.offset)   \(field.count) × \(field.size) bits   Flags \(flags)   Page \(page)")
                                            if !field.usages.isEmpty {
                                                Text("Usages  " + field.usages.joined(separator: ", "))
                                            }
                                            if let minimum = field.logicalMin, let maximum = field.logicalMax {
                                                Text("Logical range  \(minimum) to \(maximum)")
                                            }
                                            if !field.collections.isEmpty {
                                                Text("Collections  " + field.collections.joined(separator: " › "))
                                            }
                                        }
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                        .padding(.vertical, 3)
                                    }
                                }
                                .font(.system(.callout, design: .monospaced))
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
            Text("Field offsets start at the payload. Report sizes include the ID byte when present.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("This descriptor could not be parsed.").foregroundStyle(.orange)
        }
        DisclosureGroup("Raw descriptor bytes") {
            Text(bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(.top, 6)
        }
    }

    private var compatibility: some View {
        VStack(alignment: .leading, spacing: 18) {
            capability("Bluetooth reporting interval", status: "Read only",
                       detail: "Linux documents a 1–62 ms target in Bluetooth output report 0x11. The current setting has no documented readback, so this lab cannot restore an unknown prior value and leaves the control unavailable.")
            capability("Virtual gamepad and input customization", status: "Unsupported in this build",
                       detail: "CoreHID can publish a virtual controller for other apps. This build lacks Apple’s Virtual HID Device entitlement. Game recognition and coexistence with the physical controller require testing in each target game.")
            capability("Game-wide vibration scaling", status: "Unsupported",
                       detail: "A virtual gamepad can receive reports sent to it. Games that send haptics directly to the physical DualShock bypass a virtual device, so the lab cannot apply a system-wide vibration scale.")
        }
    }

    private func capability(_ title: String, status: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength: 20)
                Text(status).font(.caption.weight(.medium)).foregroundStyle(.orange)
            }
            Text(detail).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 8))
    }
}
