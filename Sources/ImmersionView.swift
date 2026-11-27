import SwiftUI

struct ImmersionMonitor: View {
    @ObservedObject var engine: ImmersionEngine
    let visible: Bool
    let accent: Color
    private var readings = State(initialValue: ImmersionTelemetry())
    private var telemetry: ImmersionTelemetry { readings.wrappedValue }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Zenless Zone Zero")
                        .font(.system(size: 35, weight: .medium)).tracking(-1.5)
                        .accessibilityAddTraits(.isHeader)
                    Label(engine.status, systemImage: engine.outputReady ? "waveform.circle.fill" : "waveform.circle")
                        .font(.callout)
                        .foregroundStyle(engine.outputReady ? Color.mint : Color.secondary)
                    if engine.canRetry { Button("Retry game audio", action: engine.retry) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Game audio spectrum").font(.subheadline.weight(.semibold))
                        Spacer()
                        if engine.capturing { Text("Live").font(.caption).foregroundStyle(.mint) }
                    }
                    spectrum
                    HStack {
                        Text("Bass")
                        Spacer()
                        Text("Treble")
                    }
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        motor("Left motor", value: telemetry.motors.x)
                        motor("Right motor", value: telemetry.motors.y)
                    }
                    .padding(.top, 9)
                }
                .padding(16)
                .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.09)) }

                HStack(alignment: .top, spacing: 20) {
                    fact("Assist presses", String(telemetry.assists))
                    fact("Impact matches", String(telemetry.matches))
                    fact("Audio analysis", milliseconds(telemetry.processingMS))
                        .help("Time spent analyzing the latest audio buffer.")
                    fact("Parry audio to motor command", milliseconds(telemetry.reportMS))
                        .help("From the first matching audio frame to motor command submission. Actual motor motion is outside this measurement.")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent parry matches").font(.subheadline.weight(.semibold))
                    Text("Listens for the metallic clash after L1 or R1. Each detected impact can produce a separate tap.")
                        .font(.caption).foregroundStyle(.secondary)
                    if telemetry.events.isEmpty {
                        Text("Matches sent to the controller appear here.")
                            .font(.callout).foregroundStyle(.secondary).padding(.top, 3)
                    }
                    ForEach(telemetry.events) { event in
                        Divider()
                        HStack {
                            Text("Defensive Assist sound")
                            Spacer()
                            Text(event.time.formatted(date: .omitted, time: .standard))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 27)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: visible && engine.capturing) {
            guard visible && engine.capturing else {
                readings.wrappedValue = .init()
                return
            }
            while !Task.isCancelled {
                let snapshot = await engine.telemetry()
                guard !Task.isCancelled else { return }
                readings.wrappedValue = snapshot
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .onChange(of: visible && engine.capturing, initial: true) { _, active in engine.setMonitoring(active) }
        .onDisappear { engine.setMonitoring(false) }
    }

    private var spectrum: some View {
        Canvas { context, size in
            let cell = size.width / Double(ImmersionSpectrum.displayEdges.count - 1)
            let graph = size.height - 4
            for row in 0...3 {
                let y = 2 + graph * Double(row) / 3
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.white.opacity(0.10)), lineWidth: 1)
            }
            for (index, level) in telemetry.spectrum.enumerated() where level > 0 {
                let height = graph * Double(level)
                let bar = CGRect(x: cell * Double(index) + 3, y: 2 + graph - height,
                                 width: max(1, cell - 6), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 3), with: .color(accent.opacity(0.55 + 0.45 * Double(level))))
            }
        }
        .frame(height: 116)
        .accessibilityLabel("Live game audio spectrum")
        .accessibilityValue(telemetry.spectrum.isEmpty ? "No audio readings" : "Peak \(Int((telemetry.spectrum.max() ?? 0) * 100)) percent")
    }

    private func motor(_ name: String, value: UInt8) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                Spacer()
                Text((Double(value) / 255).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
            ProgressView(value: Double(value), total: 255)
                .tint(accent)
        }
        .accessibilityElement(children: .combine)
    }

    private func milliseconds(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(1...2))) + " ms" } ?? "—"
    }
}

struct ImmersionControls: View {
    @ObservedObject var engine: ImmersionEngine
    let canTest: Bool
    let test: () -> Void

    var body: some View {
        inspectorGroup("Game profile") {
            Toggle("Enable Immersion", isOn: Binding(get: { engine.enabled }, set: engine.setEnabled))
            Toggle("Native game vibration is off", isOn: Binding(get: { engine.nativeOff }, set: engine.setNativeOff))
            Text("Turn off vibration in ZZZ before enabling motor output. Immersion resumes when the game is in focus.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Preset", selection: Binding(get: { engine.preset }, set: engine.select)) {
                ForEach(ImmersionPreset.allCases) { Text($0.rawValue).tag($0) }
            }
        }
        Divider()
        inspectorGroup("Motor strength") {
            setting("Master", \.intensity, in: 0...1, step: 0.01, format: percent)
            setting("Left · low frequency", \.left, in: 0...1, step: 0.01, format: percent)
            setting("Right · high frequency", \.right, in: 0...1, step: 0.01, format: percent)
            Button("Test parry tap", action: test)
                .disabled(!canTest || !engine.tuning.outputEnabled)
                .help("Play one short controller tap outside the game.")
        }
        Divider()
        inspectorGroup("Audio response") {
            setting("Match sensitivity", \.sensitivity, in: 0...1, step: 0.01, format: percent)
            setting("Low cutoff", \.lowCut, in: 40...150, step: 5) { "\(Int($0)) Hz" }
            setting("High cutoff", \.highCut, in: 3500...10_000, step: 250) {
                ($0 / 1000).formatted(.number.precision(.fractionLength(1...2))) + " kHz"
            }
            setting("Attack", \.attack, in: 0...25, step: 1) { "\(Int($0)) ms" }
            setting("Decay", \.decay, in: 0.60...1.60, step: 0.05, format: percent)
        }
    }

    private func setting(_ name: String, _ key: WritableKeyPath<ImmersionTuning, Double>,
                         in range: ClosedRange<Double>, step: Double, format: (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name)
                Spacer(minLength: 4)
                Text(format(engine.tuning[keyPath: key])).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.caption)
            Slider(value: Binding(get: { engine.tuning[keyPath: key] },
                                  set: { engine.customize(key, value: $0) }), in: range, step: step) {
                Text(name)
            }
            .labelsHidden()
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}

struct ImmersionMenuToggle: View {
    @ObservedObject var engine: ImmersionEngine

    var body: some View {
        Toggle("Immersion", isOn: Binding(get: { engine.enabled }, set: engine.setEnabled))
    }
}
