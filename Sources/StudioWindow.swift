import AppKit
import RealityKit
import SwiftUI

private let ink = Color(red: 0.045, green: 0.057, blue: 0.077)
private let inspectorBackground = Color(red: 0.073, green: 0.088, blue: 0.112)
private let accent = Color(red: 0.61, green: 0.74, blue: 1)
private let rule = Color.white.opacity(0.10)

enum StudioSection: String, CaseIterable, Identifiable {
    case controls = "Controls", immersion = "Immersion", diagnostics = "Diagnostics", connection = "Connection", profiles = "Profiles"
    var id: Self { self }
    var icon: String {
        switch self {
        case .controls: "slider.horizontal.3"
        case .immersion: "waveform"
        case .diagnostics: "waveform.path"
        case .connection: "antenna.radiowaves.left.and.right"
        case .profiles: "square.stack"
        }
    }
}

@MainActor
struct StudioWindow: View {
    @ObservedObject var controller: Controller
    @ObservedObject var cursor: DPadCursor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @StateObject private var studio = ControllerStudio()
    @StateObject private var settings = StudioSettings()
    private var section = State(initialValue: StudioSection.controls)
    private var visible = State(initialValue: true)

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                sidebar
                    .frame(width: geometry.size.width < 1060 ? 154 : 185)
                Rectangle().fill(rule).frame(width: 1)
                if section.wrappedValue == .immersion {
                    ImmersionMonitor(engine: controller.immersion, visible: visible.wrappedValue, accent: accent)
                        .layoutPriority(1)
                } else {
                    stage
                }
                Rectangle().fill(rule).frame(width: 1)
                details.frame(width: geometry.size.width < 1060 ? 224 : 284)
            }
        }
        .background(ink)
        .background(WindowVisibility(visible: visible.projectedValue))
        .preferredColorScheme(.dark)
        .tint(accent)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text("DualShock\nControl")
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 4) {
                ForEach(StudioSection.allCases) { item in
                    let selected = section.wrappedValue == item
                    Button {
                        section.wrappedValue = item
                    } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .foregroundStyle(selected ? accent : Color.secondary)
                            .background(selected ? accent.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Button("Bluetooth Lab", systemImage: "waveform.path.ecg") {
                    openWindow(id: "bluetooth-lab")
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            VStack(alignment: .leading, spacing: 7) {
                Button(cursor.enabled ? "D-pad Cursor On" : "Enable D-pad Cursor", systemImage: "cursorarrow") {
                    cursor.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint(cursor.enabled ? "Disable cursor movement" : "Move the cursor with the D-pad")
                if !cursor.status.isEmpty {
                    Text(cursor.status).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                Label(controller.hasLiveInput ? "Input active" : "No live input",
                      systemImage: controller.hasLiveInput ? "circle.fill" : "circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(controller.hasLiveInput ? Color.mint : Color.secondary)
                Text("Studio · Bluetooth").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 16)
        .padding(.top, 57)
        .padding(.bottom, 22)
        .background(ink)
    }

    private var stage: some View {
        VStack(spacing: 0) {
            Viewport(studio: studio, readings: controller.readings, visible: visible.wrappedValue)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { studio.fit(in: $0) }
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("DualShock 4")
                            .font(.system(size: 35, weight: .medium))
                            .tracking(-1.9)
                        Text("Wireless Controller · V2")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 26)
                    .padding(.top, 31)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    VStack(alignment: .trailing, spacing: 5) {
                        if let battery = controller.battery {
                            Label("\(battery)%", systemImage: controller.cable ? "bolt.fill" : "battery.75percent")
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .foregroundStyle(battery <= 15 ? Color.orange : Color.primary)
                            Text(controller.cable ? "USB power" : "Battery estimate")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Label("No battery data", systemImage: "battery.0percent")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.trailing, 24)
                    .padding(.top, 39)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    if studio.tracksMotion {
                        Text(studio.motionStatus)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 11).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .padding(20)
                            .allowsHitTesting(false)
                    }
                }
            stageControls
        }
        .layoutPriority(1)
        .background(ink)
    }

    private var stageControls: some View {
        HStack(spacing: 12) {
            ControlGroup {
                Button("Front") { studio.show(.front, animated: !reduceMotion) }
                Button("Back") { studio.show(.back, animated: !reduceMotion) }
            }
            .labelStyle(.titleAndIcon)
            ControlGroup {
                Button("Zoom out", systemImage: "minus.magnifyingglass") { studio.stepZoom(-0.12) }
                Button("Zoom in", systemImage: "plus.magnifyingglass") { studio.stepZoom(0.12) }
            }
            .labelStyle(.iconOnly)
            Spacer(minLength: 0)
            Toggle(isOn: $studio.tracksMotion) {
                Label("Track motion", systemImage: "gyroscope")
            }
            .toggleStyle(.button)
            Button("Reset view and orientation", systemImage: "arrow.counterclockwise") { studio.resetView() }
                .labelStyle(.iconOnly)
                .help("Reset view and orientation")
        }
        .controlSize(.regular)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.black.opacity(0.18))
        .overlay(alignment: .top) { Rectangle().fill(rule).frame(height: 1) }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.wrappedValue.rawValue)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.4)
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 13)
            Rectangle().fill(rule).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch section.wrappedValue {
                    case .controls: controlDetails
                    case .immersion:
                        ImmersionControls(engine: controller.immersion,
                                          canTest: controller.nativeMotorsAvailable && !controller.testing,
                                          test: controller.testImmersionPulse)
                    case .diagnostics: DiagnosticsView(readings: controller.readings, controller: controller)
                    case .connection: connectionDetails
                    case .profiles: ProfileView(settings: settings, apply: applyLight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .defaultScrollAnchor(.top)
        }
        .background(inspectorBackground)
    }

    private var controlDetails: some View {
        Group {
            inspectorGroup("Light bar") {
                ColorPicker("Color", selection: settings.color, supportsOpacity: false)
                HStack(spacing: 9) {
                    ForEach(StudioSettings.swatches, id: \.self) { rgb in
                        Button { settings.rgb = rgb } label: {
                            Circle().fill(StudioSettings.color(rgb))
                                .frame(width: 20, height: 20)
                                .padding(3)
                                .overlay { Circle().strokeBorder(settings.rgb == rgb ? accent : Color.clear) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Light color \(String(format: "#%06X", rgb))")
                    }
                }
                level("Brightness", value: $settings.brightness)
                Button("Apply light", action: applyLight)
                    .buttonStyle(.borderedProminent)
                    .disabled(!controller.connected || controller.testing)
                Text("Unset any color override in macOS Game Controllers to use app colors.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            inspectorGroup("Vibration") {
                level("Left motor", value: $settings.left)
                level("Right motor", value: $settings.right)
                HStack {
                    Button("Test left") { controller.test(left: settings.left, right: 0) }
                        .disabled(settings.left <= 0)
                    Button("Test right") { controller.test(left: 0, right: settings.right) }
                        .disabled(settings.right <= 0)
                }
                .disabled(!controller.nativeMotorsAvailable)
                HStack {
                    Button("Test both") { controller.test(left: settings.left, right: settings.right) }
                        .disabled(!controller.nativeMotorsAvailable || (settings.left == 0 && settings.right == 0))
                    Button("Stop") { controller.stopTest() }.disabled(!controller.testing)
                }
            }
        }
    }

    private var connectionDetails: some View {
        Group {
            inspectorGroup("Bluetooth") {
                fact("Input", controller.inputStatus)
                fact("Device", "054C:09CC")
                fact("Report", controller.reportSummary)
                fact("Framework", controller.nativeSummary)
                if !controller.hasLiveInput {
                    Text("Hold PS + Share to reconnect this unit. If macOS still lists an inactive link, clear it in Game Controllers first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Link("Open Game Controllers", destination: URL(string: "x-apple.systempreferences:com.apple.Game-Controller-Settings.extension")!)
            }
            Divider()
            inspectorGroup("Disconnect") {
                Toggle("Hold PS for 3 seconds", isOn: $controller.holdPSToDisconnect)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Additional 2-second shortcut").font(.caption).foregroundStyle(.secondary)
                    Picker("Additional shortcut", selection: $controller.shortcut) {
                        ForEach(Controller.Shortcut.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                }
                Picker("Inactivity timeout", selection: $controller.idleMinutes) {
                    Text("Off").tag(0)
                    ForEach([1, 5, 10, 20, 30], id: \.self) { Text("\($0) min").tag($0) }
                }
                Button(controller.disconnecting ? "Disconnecting…" : "Disconnect") { controller.disconnect() }
                    .disabled(!controller.canDisconnect || controller.disconnecting)
            }
        }
    }

    private func applyLight() {
        let color = settings.rgb
        controller.setLight(red: Double((color >> 16) & 255) / 255,
                            green: Double((color >> 8) & 255) / 255,
                            blue: Double(color & 255) / 255, brightness: settings.brightness)
    }
}

private struct Viewport: View {
    @ObservedObject var studio: ControllerStudio
    let readings: InputReadings
    let visible: Bool

    var body: some View {
        ZStack {
            RadialGradient(colors: [
                Color(red: 0.245, green: 0.30, blue: 0.37), Color(red: 0.102, green: 0.14, blue: 0.20), ink
            ], center: UnitPoint(x: 0.49, y: 0.46), startRadius: 20, endRadius: 520)
            if visible {
                RealityView { content in
                    await studio.attach(to: &content, readings: readings)
                }
                .realityViewCameraControls(.none)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { studio.orbit($0.translation) }
                    .onEnded { _ in studio.endOrbit() })
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { studio.magnify($0.magnification) }
                    .onEnded { _ in studio.endMagnify() })
                .background(ScrollZoom(onZoom: studio.stepZoom))
                .onDisappear { studio.pause() }
                .accessibilityLabel("Interactive DualShock 4 model")
                .accessibilityHint("Drag to orbit, pinch or scroll to zoom.")
            }
            if visible && !studio.status.isEmpty {
                VStack(spacing: 10) {
                    if studio.status == "Loading studio" { ProgressView().controlSize(.small) }
                    Text(studio.status).font(.callout).foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            }
        }
        .clipped()
    }
}

private struct DiagnosticsView: View {
    @ObservedObject var readings: InputReadings
    @ObservedObject var controller: Controller

    var body: some View {
        inspectorGroup("Input monitor") {
            if let input = readings.input {
                fact("Left stick", pair(input.sticks[0], input.sticks[1]))
                fact("Right stick", pair(input.sticks[2], input.sticks[3]))
                fact("L2 / R2", "\(Int(input.triggers[0] * 100))% / \(Int(input.triggers[1] * 100))%")
                Text(input.buttons.isEmpty ? "No buttons pressed" :
                    input.buttons.map(\.rawValue).sorted().joined(separator: " · "))
                    .font(.caption).foregroundStyle(accent)
                ForEach(readings.touchContacts?.isEmpty == false ? readings.touchContacts ?? [] : readings.lastTouch) { point in
                    fact(readings.touchContacts?.isEmpty == false ? "Touch" : "Last touch", "\(point.x), \(point.y)")
                }
                if let gyro = input.gyro { fact("Gyro", gyro.map(String.init).joined(separator: " / ")) }
                if let accel = input.accelerometer {
                    fact("Acceleration", "\(Int(accel.x)) / \(Int(accel.y)) / \(Int(accel.z))")
                }
            } else {
                Text("Waiting for live input.").font(.callout).foregroundStyle(.secondary)
            }
        }
        Divider()
        inspectorGroup("Device log") {
            Button("Copy log", systemImage: "document.on.document") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(controller.logs.joined(separator: "\n"), forType: .string)
            }
            .disabled(controller.logs.isEmpty)
            Text(controller.logs.suffix(12).joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func pair(_ x: Double, _ y: Double) -> String { String(format: "%+.2f / %+.2f", x, -y) }
}

func inspectorGroup<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        Text(name).font(.subheadline.weight(.semibold))
        content()
    }
}

func fact(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(name).foregroundStyle(.secondary)
        Text(value).fontDesign(.monospaced)
    }
    .font(.caption)
    .accessibilityElement(children: .combine)
}

private func level(_ label: String, value: Binding<Double>) -> some View {
    VStack(alignment: .leading, spacing: 5) {
        HStack {
            Text(label).font(.caption)
            Spacer()
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        Slider(value: value, in: 0...1, step: 0.01) { Text(label) }.labelsHidden()
    }
}
