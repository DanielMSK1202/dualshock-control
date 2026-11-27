import AppKit
import Combine
import CoreAudio
import GameController
import IOKit.hid
import OSLog
import Synchronization

struct ImmersionTelemetry: Equatable {
    struct Event: Identifiable, Equatable {
        let id: Int
        let time: Date
    }

    var spectrum: [Float] = []
    var events: [Event] = []
    var motors = SIMD2<UInt8>.zero
    var assists = 0
    var matches = 0
    var processingMS: Double?
    var reportMS: Double?
}

private final class ImmersionSession {
    let ring = ImmersionAudioRing()
    let source: DispatchSourceUserDataAdd
    var tap: ImmersionAudioTap? // Capture queue only.

    init(queue: DispatchQueue) { source = DispatchSource.makeUserDataAddSource(queue: queue) }
}

// Runtime state is confined to queue. HAL only signals its dispatch source.
private final class ImmersionRuntime: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.dualshock.control.immersion", qos: .userInitiated)
    private let logger = Logger(subsystem: "local.dualshock.control", category: "immersion")
    private weak var session: ImmersionSession?
    private var analyzer: ImmersionSpectrum?
    private var parry = ImmersionParry()
    private var tuning = ImmersionTuning()
    private var device: IOHIDDevice?
    private var handles: GCDeviceHaptics?
    private var nativePlayback: ControllerHaptics?
    private var permitted = false
    private var onOutputFailure: ((String) -> Void)?
    private var pulse: ImmersionPulse?
    private var pendingReport: (time: Double, measured: Bool)?
    private var pulseID = 0
    private var lastPulseStart = -Double.infinity
    private var lastReceive = 0.0
    private var nextFrameTime: Double?
    private var nextMeter = 0.0
    private var sequence = 0
    private var output = SIMD2<UInt8>.zero
    private var stopOwed = false
    private var outputFault = false
    private var monitoring = false
    private var telemetry = ImmersionTelemetry()
    let outputGeneration = Atomic(0)
    private var generation = 0
    private var mayWrite: Bool { permitted && outputGeneration.load(ordering: .acquiring) == generation }

    func configure(_ session: ImmersionSession?, spectrum: ImmersionSpectrum?, failure: ((String) -> Void)? = nil) {
        pause()
        self.session = session
        self.analyzer = spectrum
        onOutputFailure = failure
        parry = ImmersionParry()
        if spectrum != nil { outputFault = false }
        telemetry = ImmersionTelemetry()
        lastReceive = 0
        nextFrameTime = nil
        nextMeter = 0
    }

    func setOutput(_ target: IOHIDDevice?, handles: GCDeviceHaptics?, permitted: Bool, generation: Int) {
        let changed = device != target || self.handles !== handles || self.permitted != permitted
        if changed {
            pause()
            nativePlayback?.stop()
            nativePlayback = nil
        }
        if device != target {
            stopOwed = false
            output = .zero
        }
        device = target
        self.handles = handles
        self.permitted = permitted
        self.generation = generation
        if changed, mayWrite, let handles {
            let playback = ControllerHaptics(handles)
            nativePlayback = playback
            try? playback.prepare()
        }
        if changed && mayWrite {
            let route = nativePlayback == nil ? "Bluetooth HID" : "CoreHaptics"
            logger.notice("Immersion armed on \(route, privacy: .public)")
        }
    }

    func update(_ tuning: ImmersionTuning) {
        if self.tuning != tuning { pause() }
        self.tuning = tuning
    }

    func setMonitoring(_ active: Bool) { monitoring = active }
    func snapshot() -> ImmersionTelemetry { telemetry }
    func lastSample() -> Double { lastReceive }

    func input(_ buttons: Set<PadButton>, at time: Double) {
        guard mayWrite, !outputFault else { return }
        if ImmersionAssistInput.cancels(buttons) {
            stopPulse()
        } else if ImmersionAssistInput.switchesAgent(buttons) {
            telemetry.assists += 1
            if telemetry.assists == 1 { logger.notice("Receiving physical assist input from DualShock") }
        }
        parry.input(buttons, at: time)
    }

    func consume(_ current: ImmersionSession) {
        guard session === current, let analyzer else { return }
        if current.ring.takeDrop() {
            analyzer.reset()
            stopPulse()
            parry.resetAudio()
            nextFrameTime = nil
        }
        current.ring.drain { samples, host, arrival in
            let now = HIDTiming.seconds()
            let received = HIDTiming.seconds(arrival)
            if lastReceive == 0 { logger.notice("Receiving process-tap audio frames") }
            lastReceive = received
            let hostTime = HIDTiming.seconds(host)
            let hasTimestamp = host != 0 && (-0.040...0.180).contains(received - hostTime)
            let duration = Double(samples.count) / analyzer.sampleRate
            let first = hasTimestamp ? hostTime : received - duration
            guard now - received < 0.080, permitted || monitoring else {
                analyzer.reset()
                parry.resetAudio()
                nextFrameTime = nil
                return
            }
            if let nextFrameTime, abs(nextFrameTime - first) > 0.035 {
                analyzer.reset()
                stopPulse()
                parry.resetAudio()
            }
            nextFrameTime = first + duration
            analyzer.append(samples, firstTime: first) { time in
                if monitoring { telemetry.processingMS = (HIDTiming.seconds() - now) * 1000 }
                guard mayWrite, !outputFault, device != nil, let bank = analyzer.matchBank else { return }
                guard let match = parry.analyze(level: analyzer.impactLevel(tuning), at: time,
                                                sensitivity: tuning.sensitivity, bank: bank,
                                                clash: analyzer.swordClashSpectrum(),
                                                signature: analyzer.parrySignature) else { return }
                telemetry.matches += 1
                if telemetry.matches == 1 {
                    let source = parry.matchedSwordClash ? "sword clash" : "impact signature"
                    logger.notice("First Defensive Assist match: \(source, privacy: .public)")
                }
                let now = HIDTiming.seconds()
                let sinceLastPulse = now - lastPulseStart
                guard now - received < 0.080, tuning.outputEnabled, sinceLastPulse >= 0.042 else { return }
                let followUp = match == .followUp || sinceLastPulse < 0.32
                let gap = pulse != nil ? 0.024 : 0
                if gap > 0 { stopPulse() }
                let effect = ImmersionPulse(tuning: tuning, started: now + gap, followUp: followUp)
                pulse = effect
                pendingReport = (parry.matchedSwordClash ? time : time - analyzer.signatureSpan, hasTimestamp)
                pulseID += 1
                if gap > 0 {
                    let id = pulseID
                    queue.asyncAfter(deadline: .now() + gap) { [weak self] in self?.begin(effect, id: id) }
                } else {
                    begin(effect, id: pulseID)
                }
            }
            if monitoring, now >= nextMeter {
                nextMeter = now + 0.10
                telemetry.spectrum = analyzer.display()
            }
        }
    }

    private func begin(_ effect: ImmersionPulse, id: Int) {
        guard pulseID == id else { return }
        let now = HIDTiming.seconds()
        guard mayWrite, !outputFault, now - lastReceive < 0.15, now - effect.started < 0.060 else {
            stopPulse()
            return
        }
        lastPulseStart = now
        if let nativePlayback {
            guard startPlayback(nativePlayback, effect: effect) else { return }
            recordPlayback("CoreHaptics")
        }
        step(effect, id: id, at: HIDTiming.seconds())
    }

    private func step(_ effect: ImmersionPulse, id: Int, at now: Double) {
        guard pulseID == id, permitted, !outputFault else { return }
        guard mayWrite, now - lastReceive < 0.15 else {
            stopPulse()
            return
        }
        let motors = effect.motors(at: now)
        if motors != output {
            if nativePlayback != nil {
                output = motors
                telemetry.motors = motors
            } else {
                guard send(motors) else { return }
                if motors != .zero { recordPlayback("Bluetooth HID") }
            }
        }
        let remaining = effect.started + effect.duration - now
        if remaining <= 0 {
            pulse = nil
            pendingReport = nil
        } else {
            let next = effect.started + min(effect.duration, (floor((now - effect.started) / 0.025) + 1) * 0.025)
            queue.asyncAfter(deadline: .now() + max(0.001, next - HIDTiming.seconds())) { [weak self] in
                self?.step(effect, id: id, at: HIDTiming.seconds())
            }
        }
    }

    private func startPlayback(_ playback: ControllerHaptics, effect: ImmersionPulse) -> Bool {
        do {
            try playback.play(effect)
            return true
        } catch {
            outputFault = true
            stopPulse()
            let message = "Controller haptics failed. Reconnect or retry."
            logger.error("CoreHaptics output failed: \(error.localizedDescription, privacy: .public)")
            onOutputFailure?(message)
            return false
        }
    }

    private func recordPlayback(_ transport: String) {
        guard let (time, measured) = pendingReport else { return }
        pendingReport = nil
        sequence += 1
        telemetry.events.insert(.init(id: sequence, time: .now), at: 0)
        if telemetry.events.count > 8 { telemetry.events.removeLast() }
        let delay = (HIDTiming.seconds() - time) * 1000
        telemetry.reportMS = measured && delay >= 0 ? delay : nil
        if telemetry.events.count == 1 {
            logger.notice("First parry pulse submitted through \(transport, privacy: .public)")
        }
    }

    private func write(_ motors: SIMD2<UInt8>) -> IOReturn {
        guard let device else { return kIOReturnNoDevice }
        let bytes = DS4Report.motorOutput(left: motors.x, right: motors.y)
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(bytes[0]), bytes, bytes.count)
    }

    private func send(_ motors: SIMD2<UInt8>) -> Bool {
        // A timed-out nonzero report might have made it to the controller.
        if motors != .zero { stopOwed = true }
        let result = write(motors)
        guard result == kIOReturnSuccess else {
            outputFault = true
            stopPulse()
            let code = String(format: "0x%08X", UInt32(bitPattern: result))
            logger.error("Bluetooth motor output failed: \(code, privacy: .public)")
            onOutputFailure?("Bluetooth motor output failed (\(code)). Reconnect or retry.")
            return false
        }
        stopOwed = motors != .zero
        output = motors
        telemetry.motors = motors
        return true
    }

    private func stopPulse() {
        pulseID += 1
        pulse = nil
        pendingReport = nil
        nativePlayback?.cancel()
        if stopOwed {
            var result = write(.zero)
            if result != kIOReturnSuccess, result != kIOReturnNoDevice { result = write(.zero) }
            stopOwed = result != kIOReturnSuccess && result != kIOReturnNoDevice
            if stopOwed { logger.error("Bluetooth did not acknowledge the zero-motor report") }
        }
        output = .zero
        telemetry.motors = .zero
    }

    private func pause() {
        stopPulse()
        parry.reset()
    }
}

final class ImmersionEngine: ObservableObject {
    static let gameBundleID = "com.hoyoverse.nap"

    @Published private(set) var enabled: Bool
    @Published private(set) var nativeOff: Bool
    @Published private(set) var preset: ImmersionPreset
    @Published private(set) var tuning: ImmersionTuning
    @Published private(set) var status = "Off"
    @Published private(set) var capturing = false
    @Published private(set) var canRetry = false
    @Published private(set) var outputReady = false

    private let defaults = UserDefaults.standard
    private let workspace = NSWorkspace.shared
    private let runtime = ImmersionRuntime()
    private let audioQueue = DispatchQueue(label: "local.dualshock.control.audio-tap", qos: .userInitiated)
    private var observers: [NSObjectProtocol] = []
    private var watch: Timer?
    private var session: ImmersionSession?
    private var gamePID: pid_t?
    private var device: IOHIDDevice?
    private var live = false
    private var testing = false
    private var foreground = false
    private var sleeping = false
    private var tapStarted: Double?
    private var retryAt = 0.0
    private var deadline = 0.0
    private var restarts = 0
    private var failure: String?
    private var monitoring = false
    private var matchingRate = false
    private var nativeHandles: GCDeviceHaptics?
    private var routedHandles: GCDeviceHaptics?
    private var routedDevice: IOHIDDevice?
    private var routedPermit = false
    private var gameplayActivity: NSObjectProtocol?

    init() {
        enabled = defaults.bool(forKey: "immersionEnabled")
        nativeOff = defaults.bool(forKey: "immersionNativeOff")
        let saved = defaults.string(forKey: "immersionPreset").flatMap(ImmersionPreset.init(rawValue:)) ?? .subtle
        preset = saved
        var custom = defaults.data(forKey: "immersionCustom").flatMap { try? JSONDecoder().decode(ImmersionTuning.self, from: $0) }
            ?? .init()
        custom.clamp()
        tuning = saved == .custom ? custom : saved.tuning
        pushTuning()

        let center = workspace.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if note.name == NSWorkspace.willSleepNotification { self.sleeping = true }
                if note.name == NSWorkspace.didWakeNotification { self.sleeping = false }
                self.refresh()
            })
        }
        refresh()
    }

    deinit {
        observers.forEach(workspace.notificationCenter.removeObserver)
        watch?.invalidate()
        session?.source.cancel()
        if let session { audioQueue.async { session.tap?.close(); session.tap = nil } }
        if let gameplayActivity { ProcessInfo.processInfo.endActivity(gameplayActivity) }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: "immersionEnabled")
        resetAttempts()
        refresh()
    }

    func setNativeOff(_ value: Bool) {
        nativeOff = value
        defaults.set(value, forKey: "immersionNativeOff")
        refresh()
    }

    func select(_ value: ImmersionPreset) {
        guard preset != value else { return }
        if value != .custom { tuning = value.tuning }
        else if let data = defaults.data(forKey: "immersionCustom"),
                var custom = try? JSONDecoder().decode(ImmersionTuning.self, from: data) {
            custom.clamp()
            tuning = custom
        }
        preset = value
        defaults.set(value.rawValue, forKey: "immersionPreset")
        pushTuning()
    }

    func customize(_ key: WritableKeyPath<ImmersionTuning, Double>, value: Double) {
        var updated = tuning
        updated[keyPath: key] = value
        updated.clamp()
        guard updated != tuning else { return }
        tuning = updated
        preset = .custom
        defaults.set(preset.rawValue, forKey: "immersionPreset")
        defaults.set(try? JSONEncoder().encode(updated), forKey: "immersionCustom")
        pushTuning()
    }

    func setController(_ target: IOHIDDevice?, live: Bool) {
        guard device != target || self.live != live else { return }
        if device != target || !live { resetAttempts() }
        device = target
        self.live = live
        refresh()
    }

    func setNativeHaptics(_ handles: GCDeviceHaptics?) {
        guard nativeHandles !== handles else { return }
        nativeHandles = handles
        refresh()
    }

    func setTesting(_ active: Bool) {
        guard testing != active else { return }
        testing = active
        refresh()
        if active && enabled { runtime.queue.sync {} }
    }

    func afterStoppingOutput(_ action: @escaping () -> Void) {
        let work = DispatchWorkItem(block: action)
        runtime.queue.async { DispatchQueue.global(qos: .userInitiated).async(execute: work) }
    }

    func input(_ buttons: Set<PadButton>, timestamp: UInt64) {
        guard outputReady, ImmersionAssistInput.switchesAgent(buttons) || ImmersionAssistInput.cancels(buttons) else { return }
        let now = HIDTiming.seconds()
        let sample = timestamp == 0 ? now : HIDTiming.seconds(timestamp)
        let time = abs(now - sample) < 0.15 ? sample : now
        runtime.queue.async { [runtime] in runtime.input(buttons, at: time) }
    }

    func retry() {
        close()
        resetAttempts()
        refresh()
    }

    func shutdown() {
        sleeping = true
        refresh()
        runtime.queue.sync {}
    }

    func setMonitoring(_ active: Bool) {
        guard monitoring != active else { return }
        monitoring = active
        runtime.queue.async { [runtime] in runtime.setMonitoring(active) }
    }

    func telemetry() async -> ImmersionTelemetry {
        await withCheckedContinuation { continuation in
            runtime.queue.async { [runtime] in continuation.resume(returning: runtime.snapshot()) }
        }
    }

    private func pushTuning() {
        let tuning = tuning
        runtime.queue.async { [runtime] in runtime.update(tuning) }
    }

    private func resetAttempts() {
        failure = nil
        restarts = 0
        retryAt = 0
        deadline = HIDTiming.seconds() + 15
    }

    private func refresh() {
        let game = workspace.runningApplications.first {
            $0.bundleIdentifier?.lowercased() == Self.gameBundleID && !$0.isTerminated
        }?.processIdentifier
        if gamePID != game {
            close()
            gamePID = game
            resetAttempts()
        }
        foreground = game != nil && workspace.frontmostApplication?.processIdentifier == game
        let wantsCapture = enabled && !sleeping && game != nil && live && device != nil
        if wantsCapture {
            if watch == nil {
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkAudio() }
                timer.tolerance = 0.08
                RunLoop.main.add(timer, forMode: .common)
                watch = timer
            }
            if let game, session == nil, failure == nil, HIDTiming.seconds() >= retryAt { start(pid: game) }
        } else {
            watch?.invalidate()
            watch = nil
            close()
        }
        let permit = wantsCapture && capturing && matchingRate && nativeOff && foreground && !testing && failure == nil
        routeOutput(live ? device : nil, permit: permit)
        if permit && gameplayActivity == nil {
            gameplayActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                     reason: "Track controller feedback while ZZZ is active")
        } else if !permit, let activity = gameplayActivity {
            ProcessInfo.processInfo.endActivity(activity)
            gameplayActivity = nil
        }
        updateStatus()
    }

    private func routeOutput(_ target: IOHIDDevice?, permit: Bool) {
        if outputReady != permit { outputReady = permit }
        let handles = target == nil ? nil : nativeHandles
        guard routedDevice != target || routedHandles !== handles || routedPermit != permit else { return }
        routedDevice = target
        routedHandles = handles
        routedPermit = permit
        let version = runtime.outputGeneration.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        runtime.queue.async { [runtime] in
            runtime.setOutput(target, handles: handles, permitted: permit, generation: version)
        }
    }

    private func checkAudio() {
        let now = HIDTiming.seconds()
        if let current = session, let tapStarted {
            runtime.queue.async { [weak self, weak current, runtime] in
                let last = runtime.lastSample()
                DispatchQueue.main.async { [weak self, weak current] in
                    guard let self, let current, session === current else { return }
                    if now - max(tapStarted, last) > 2.5 {
                        close()
                        if restarts == 0 {
                            restarts += 1
                            retryAt = now + 0.5
                        } else {
                            failure = "No game audio received. Check System Audio Recording permission and retry."
                        }
                        refresh()
                    } else if !capturing, last > 0 {
                        capturing = true
                        refresh()
                    }
                }
            }
        } else if session == nil, failure == nil {
            refresh()
        }
    }

    private func start(pid: pid_t) {
        let current = ImmersionSession(queue: runtime.queue)
        session = current
        current.source.setEventHandler { [weak runtime, weak current] in
            if let current { runtime?.consume(current) }
        }
        current.source.resume()
        audioQueue.async { [weak self, current] in
            let result = Result {
                let source = current.source
                let tap = try ImmersionAudioTap(pid: pid, ring: current.ring) { source.add(data: 1) }
                current.tap = tap
                guard let spectrum = ImmersionSpectrum(sampleRate: tap.sampleRate) else { throw ImmersionAudioTap.Failure.format }
                return spectrum
            }
            DispatchQueue.main.async { [weak self, current] in
                guard let self, session === current else { return }
                switch result {
                case .success(let spectrum):
                    self.matchingRate = spectrum.matchBank != nil
                    runtime.queue.async { [weak self, runtime] in
                        runtime.configure(current, spectrum: spectrum) { [weak self, weak current] message in
                            DispatchQueue.main.async { [weak self, weak current] in
                                guard let self, let current, session === current else { return }
                                close()
                                failure = message
                                refresh()
                            }
                        }
                    }
                    tapStarted = HIDTiming.seconds()
                    current.source.add(data: 1)
                case .failure(let error):
                    close()
                    if case ImmersionAudioTap.Failure.waiting = error, HIDTiming.seconds() < deadline {
                        retryAt = HIDTiming.seconds() + 1
                    } else {
                        failure = error.localizedDescription
                    }
                }
                refresh()
            }
        }
    }

    private func close() {
        guard let current = session else { return }
        session = nil
        tapStarted = nil
        capturing = false
        matchingRate = false
        routeOutput(nil, permit: false)
        runtime.queue.async { [runtime] in runtime.configure(nil, spectrum: nil) }
        current.source.cancel()
        audioQueue.async {
            current.tap?.close()
            current.tap = nil
        }
    }

    private func updateStatus() {
        let message: String
        if !enabled { message = "Off" }
        else if sleeping { message = "Paused for sleep" }
        else if gamePID == nil { message = "Waiting for Zenless Zone Zero" }
        else if !live { message = "Waiting for live DualShock input" }
        else if let failure { message = failure }
        else if !capturing { message = "Connecting to game audio…" }
        else if !matchingRate { message = "This audio sample rate is unsupported for parry matching" }
        else if !nativeOff { message = "Listening · native vibration confirmation required" }
        else if testing { message = "Paused for controller test" }
        else if !foreground { message = "Listening · haptics resume in the game" }
        else { message = "Waiting for Defensive Assist impact" }
        if status != message { status = message }
        let retryable = failure != nil && enabled && live && gamePID != nil
        if canRetry != retryable { canRetry = retryable }
    }
}
