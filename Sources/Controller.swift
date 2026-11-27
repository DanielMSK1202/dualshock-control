import AppKit
import Combine
import GameController
import IOBluetooth
import IOKit.hid
import OSLog

final class InputReadings: ObservableObject {
    @Published var input: PadInput?
    @Published var touchContacts: [PadInput.Touch]?
    @Published var lastTouch: [PadInput.Touch] = []
    var renderInput: PadInput?
    var renderTouches: [PadInput.Touch] = []
    var sampleTime: TimeInterval = 0
    var light: SIMD3<Float>?
    weak var nativeMotion: GCMotion?
}

final class Controller: ObservableObject {
    enum Shortcut: String, CaseIterable, Identifiable {
        case off = "Off", shareOptions = "Share + Options", l1r1Options = "L1 + R1 + Options"
        var id: Self { self }
        var buttons: Set<PadButton> {
            switch self {
            case .off: return []
            case .shareOptions: return [.share, .options]
            case .l1r1Options: return [.l1, .r1, .options]
            }
        }
    }

    @Published private(set) var connected = false
    @Published private(set) var hasLiveInput = false
    let readings = InputReadings()
    let immersion = ImmersionEngine()
    @Published private(set) var battery: Int?
    @Published private(set) var cable = false
    @Published private(set) var reportSummary = "Waiting for input"
    @Published private(set) var nativeSummary = "Searching"
    @Published private(set) var logs: [String] = []
    @Published private(set) var disconnecting = false
    @Published private(set) var canDisconnect = false
    @Published private(set) var testing = false
    @Published private(set) var hidDescriptor: Data?
    @Published private(set) var featureResults: [DS4Feature: [String]] = [:]
    @Published private(set) var readingFeatures = false
    private var hidTiming = HIDTiming()
    private let featureQueue = DispatchQueue(label: "local.dualshock.control.feature", qos: .userInitiated)
    private var featureRequest = UUID()
    @Published var shortcut: Shortcut {
        didSet {
            UserDefaults.standard.set(shortcut.rawValue, forKey: "disconnectShortcut")
            chordSince = nil
        }
    }
    @Published var holdPSToDisconnect: Bool {
        didSet {
            UserDefaults.standard.set(holdPSToDisconnect, forKey: "holdPSToDisconnect")
            psHold = PSButtonHold()
        }
    }
    @Published var idleMinutes: Int {
        didSet {
            UserDefaults.standard.set(idleMinutes, forKey: "idleMinutes")
            lastActivity = now
        }
    }

    private let manager = IOHIDManagerCreate(nil, 0)
    private let logger = Logger(subsystem: "local.dualshock.control", category: "controller")
    private var devices: [IOHIDDevice] = []
    private var device: IOHIDDevice? { devices.first }
    private var timer: Timer?
    private var frame: PadInput?
    private var contacts: [PadInput.Touch]?
    private var lastReport: TimeInterval?
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var chordSince: TimeInterval?
    private var psHold = PSButtonHold()
    private var lastTouch: [PadInput.Touch] = []
    private var abortAutomaticDisconnect = false
    private var native: GCController?
    private var nextNativeScan: TimeInterval = 0
    private var nextActivation: TimeInterval = 0
    private var activationAttempts = 0
    private var seen = Set<String>()
    private var initialGyro: [Int]?
    private var motorTest: ControllerHaptics?
    private var testTask: DispatchWorkItem?
    private var disconnectedDeadline: TimeInterval?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init() {
        let defaults = UserDefaults.standard
        shortcut = Shortcut(rawValue: defaults.string(forKey: "disconnectShortcut") ?? "") ?? .off
        holdPSToDisconnect = defaults.object(forKey: "holdPSToDisconnect") as? Bool ?? true
        idleMinutes = defaults.integer(forKey: "idleMinutes")
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: 0x054c, kIOHIDProductIDKey: 0x09cc,
            kIOHIDTransportKey: "Bluetooth", kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 5
        ] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, result, _, device in
            guard let context, result == kIOReturnSuccess else { return }
            Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerRegisterInputReportWithTimeStampCallback(manager, { context, result, sender, type, id, bytes, length, timestamp in
            guard let context, let sender, length > 0 else { return }
            let source = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let controller = Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue()
            guard controller.device == source else { return }
            if result == kIOReturnSuccess {
                if type == kIOHIDReportTypeInput, timestamp != 0 {
                    controller.hidTiming.record(at: HIDTiming.seconds(timestamp), id: id)
                }
                controller.receive(Array(UnsafeBufferPointer(start: bytes, count: length)), id: id, timestamp: timestamp)
            } else {
                controller.logOnce("Input error " + Controller.code(result))
            }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        log("IOHIDManagerOpen \(Self.code(result))")
        if result != kIOReturnSuccess {
            log("Check Input Monitoring in Privacy & Security if macOS denied controller access.")
        }
        for match in (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? [] { attach(match) }
        let ticker = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.immersion.shutdown()
            self?.stopTest()
        }
    }

    deinit {
        timer?.invalidate()
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func attach(_ device: IOHIDDevice) {
        guard !devices.contains(device) else { return }
        devices.append(device)
        if devices.count == 1 { selectDevice() }
        else { log("Additional matching device connected. Keeping the current controller.") }
        nextNativeScan = 0
    }

    private func detach(_ device: IOHIDDevice) {
        let wasSelected = self.device == device
        devices.removeAll { $0 == device }
        guard wasSelected else { return }
        clearTest()
        selectDevice()
        log("Bluetooth HID device removed")
    }

    private func selectDevice() {
        immersion.setController(device, live: false)
        connected = device != nil
        hidTiming.reset()
        hidDescriptor = device.flatMap { IOHIDDeviceGetProperty($0, kIOHIDReportDescriptorKey as CFString) as? Data }
        featureRequest = UUID()
        featureResults = [:]
        readingFeatures = false
        hasLiveInput = false
        canDisconnect = bluetoothAddress != nil
        disconnecting = false
        disconnectedDeadline = nil
        abortAutomaticDisconnect = false
        frame = nil
        contacts = nil
        readings.input = nil
        readings.renderInput = nil
        readings.renderTouches = []
        readings.light = nil
        readings.nativeMotion = nil
        readings.touchContacts = nil
        lastTouch = []
        readings.lastTouch = []
        psHold = PSButtonHold()
        battery = nil
        cable = false
        lastReport = nil
        lastActivity = now
        chordSince = nil
        native = nil
        immersion.setNativeHaptics(nil)
        nativeSummary = connected ? "Checking GameController" : "Waiting for controller"
        reportSummary = "Waiting for input"
        seen.removeAll()
        initialGyro = nil
        nextNativeScan = 0
        nextActivation = now + 0.35
        activationAttempts = 0
        if let device {
            let version = IOHIDDeviceGetProperty(device, kIOHIDVersionNumberKey as CFString) as? NSNumber
            log("Bluetooth HID 054C:09CC connected, version \(version.map { String(format: "0x%04X", $0.intValue) } ?? "unknown")")
            log("GameController.supportsHIDDevice = \(GCController.supportsHIDDevice(device))")
        }
    }

    private func receive(_ bytes: [UInt8], id: UInt32, timestamp: UInt64) {
        let label = String(format: "0x%02X", id)
        guard let decoded = DS4Report.input(bytes, id: id) else {
            logOnce("Unrecognized input \(label) / \(bytes.count) B")
            return
        }
        let key = "Input \(label) / \(bytes.count) B"
        if id == 0x11 && !DS4Report.validCRC(bytes) {
            logOnce(key + ", dropped invalid CRC")
            return
        }
        logOnce(key + (id == 0x11 ? ", CRC verified" : ""))
        let time = now
        if id == 0x01 && frame?.gyro != nil && time - (lastReport ?? 0) < 0.4 { return }
        if id == 0x11 { activationAttempts = 0 }
        let summary = "\(label) · \(bytes.count) bytes"
        if reportSummary != summary { reportSummary = summary }
        lastReport = time
        if immersion.outputReady, let previous = frame?.buttons, previous != decoded.buttons {
            let pressed = decoded.buttons.subtracting(previous)
            if !pressed.isEmpty { immersion.input(pressed, timestamp: timestamp) }
        }
        frame = decoded
        if id == 0x01 { contacts = nil }
        if let touches = decoded.touches {
            contacts = touches
            if !touches.isEmpty { lastTouch = touches }
        }
        readings.renderInput = decoded
        readings.renderTouches = contacts ?? []
        readings.sampleTime = time
        if let level = decoded.battery {
            logOnce("Battery field received: \(level)% estimate, USB power \(decoded.cable ? "present" : "absent")", key: "battery")
        }
        if !decoded.buttons.isEmpty { logOnce("Button activity received", key: "buttons") }
        if decoded.sticks.prefix(2).contains(where: { abs($0) > 0.18 }) { logOnce("Left stick activity received") }
        if decoded.sticks.suffix(2).contains(where: { abs($0) > 0.18 }) { logOnce("Right stick activity received") }
        if decoded.triggers[0] > 0.08 { logOnce("L2 analog activity received") }
        if decoded.triggers[1] > 0.08 { logOnce("R2 analog activity received") }
        if contacts?.isEmpty == false { logOnce("Touch contact received") }
        if let gyro = decoded.gyro {
            if let initialGyro, zip(initialGyro, gyro).contains(where: { abs($0 - $1) > 1_000 }) {
                logOnce("Gyroscope movement received")
            }
            initialGyro = initialGyro ?? gyro
        }
        if decoded.active || contacts?.isEmpty == false {
            lastActivity = now
        }
        let combo = shortcut.buttons
        if !combo.isEmpty && combo.isSubset(of: decoded.buttons) { chordSince = chordSince ?? now }
        else { chordSince = nil }
        if holdPSToDisconnect, psHold.update(pressed: decoded.buttons.contains(.ps), at: time),
           canDisconnect, !disconnecting, !abortAutomaticDisconnect {
            disconnect(reason: "PS held for 3 seconds")
        }
    }

    private func refresh() {
        let time = now
        guard connected else { return }
        if time >= nextNativeScan {
            nextNativeScan = time + 1
            scanNative()
        }
        if frame?.gyro == nil, !testing, !readingFeatures, activationAttempts < 3, time >= nextActivation {
            activationAttempts += 1
            nextActivation = time + 2
            readFeatures([.calibration], requestExtendedInput: true)
        }
        let streaming = lastReport.map { time - $0 < 1.5 } ?? false
        if hasLiveInput != streaming {
            hasLiveInput = streaming
            immersion.setController(device, live: streaming && !disconnecting)
        }
        let latest = streaming ? frame : nil
        if !streaming { readings.renderInput = nil; readings.renderTouches = [] }
        if readings.input != latest { readings.input = latest }
        if battery != latest?.battery { battery = latest?.battery }
        let usbPower = latest?.cable ?? false
        if cable != usbPower { cable = usbPower }
        let latestTouches = streaming ? contacts : nil
        if readings.touchContacts != latestTouches { readings.touchContacts = latestTouches }
        if readings.lastTouch != lastTouch { readings.lastTouch = lastTouch }
        if let deadline = disconnectedDeadline, time >= deadline {
            disconnectedDeadline = nil
            disconnecting = false
            immersion.setController(device, live: streaming)
            abortAutomaticDisconnect = true
            log("Bluetooth accepted the disconnect request, but HID remained connected.")
        }
        guard streaming, canDisconnect, !disconnecting, !abortAutomaticDisconnect else { return }
        if let chordSince, time - chordSince >= 2 {
            disconnect(reason: shortcut.rawValue)
        } else if idleMinutes > 0, time - lastActivity >= Double(idleMinutes * 60) {
            disconnect(reason: "inactivity timer")
        }
    }

    private func scanNative() {
        let candidates = GCController.controllers().filter { $0.extendedGamepad is GCDualShockGamepad }
        let single = candidates.count == 1 && devices.count == 1 ? candidates.first : nil
        if native !== single {
            motorTest?.stop()
            motorTest = nil
            native = single
            immersion.setNativeHaptics(ControllerHaptics.handles(single))
            readings.nativeMotion = single?.motion
        }
        let summary: String
        if let single {
            let handles = ControllerHaptics.handles(single) != nil
            summary = "GameController · \(handles ? "independent haptics" : "CoreHaptics unavailable")"
        } else {
            summary = candidates.isEmpty ? "GameController unavailable · using HID" : "Multiple controllers · using HID"
        }
        if nativeSummary != summary {
            nativeSummary = summary
            log(summary + " (\(GCController.controllers().count) enumerated)")
        }
    }

    var nativeMotorsAvailable: Bool { ControllerHaptics.handles(native) != nil }

    func timingSnapshot() -> HIDTiming.Snapshot { hidTiming.snapshot() }

    func readFeatures() { readFeatures(DS4Feature.allCases) }

    private func readFeatures(_ features: [DS4Feature], requestExtendedInput: Bool = false) {
        guard let device, !readingFeatures, !disconnecting else { return }
        readingFeatures = true
        let request = featureRequest
        featureQueue.async { [weak self] in
            func get(_ id: Int, size: Int) -> (IOReturn, [UInt8]) {
                var bytes = [UInt8](repeating: 0, count: size)
                bytes[0] = UInt8(id)
                var length = bytes.count
                let status = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, id, &bytes, &length)
                return (status, Array(bytes.prefix(max(0, min(length, bytes.count)))))
            }

            if requestExtendedInput {
                // SDL documents the 0x02 Feature GET as a switch to extended Bluetooth input.
                _ = get(0x02, size: 64)
            }
            let results = features.map { feature in
                let (status, bytes) = get(feature.rawValue, size: feature.size + 1)
                let lines = status == kIOReturnSuccess ? feature.decode(bytes) :
                    ["Unavailable · macOS HID returned \(Self.code(status))."]
                return (feature, lines)
            }
            DispatchQueue.main.async {
                guard let self, self.featureRequest == request else { return }
                self.readingFeatures = false
                for (feature, lines) in results where self.featureResults[feature] != lines {
                    self.featureResults[feature] = lines
                    self.log("\(feature.title) · \(lines.joined(separator: " · "))")
                }
            }
        }
    }

    func setLight(red: Double, green: Double, blue: Double, brightness: Double) {
        guard !testing else { return }
        let rgb = (Self.byte(red * brightness), Self.byte(green * brightness), Self.byte(blue * brightness))
        if send("Light bar", rgb: rgb) {
            readings.light = SIMD3(Float(rgb.0), Float(rgb.1), Float(rgb.2)) / 255
        }
    }

    func test(left: Double, right: Double) {
        testMotors(left: left, right: right, duration: 0.65)
    }

    func testImmersionPulse() {
        guard !immersion.outputReady else { return }
        let pulse = ImmersionPulse(tuning: immersion.tuning, started: 0)
        testMotors(left: pulse.peak.x, right: pulse.peak.y, duration: pulse.duration, pulse: pulse)
    }

    private func testMotors(left: Double, right: Double, duration: Double, pulse: ImmersionPulse? = nil) {
        stopTest()
        guard connected, left > 0 || right > 0, let handles = ControllerHaptics.handles(native) else { return }
        immersion.setTesting(true)
        let playback = motorTest ?? ControllerHaptics(handles)
        motorTest = playback
        do {
            if let pulse {
                try playback.play(pulse)
            } else {
                if left > 0 { try playback.play(at: .leftHandle, intensity: left, duration: duration) }
                if right > 0 { try playback.play(at: .rightHandle, intensity: right, duration: duration) }
            }
            log("CoreHaptics pulse left \(Int(left * 100))%, right \(Int(right * 100))%")
            queueTestStop(after: duration + 0.05)
        } catch {
            playback.stop()
            motorTest = nil
            immersion.setTesting(false)
            log("CoreHaptics failed: \(error.localizedDescription)")
        }
    }

    private func queueTestStop(after delay: Double) {
        testing = true
        let work = DispatchWorkItem { [weak self] in self?.stopTest() }
        testTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func clearTest() {
        testTask?.cancel()
        testTask = nil
        if testing { motorTest?.stop() }
        testing = false
        immersion.setTesting(false)
    }

    func stopTest() {
        clearTest()
    }

    @discardableResult
    private func send(_ description: String, rgb: (UInt8, UInt8, UInt8)) -> Bool {
        guard let device else { return false }
        let bytes = immersion.enabled ? DS4Report.lightOutput(rgb: rgb) : DS4Report.output(rgb: rgb)
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(bytes[0]), bytes, bytes.count)
        let payload = " RGB=\(rgb.0),\(rgb.1),\(rgb.2)"
        log("\(description) · HID 0x11 / 78 B\(payload) · \(Self.code(result))")
        return result == kIOReturnSuccess
    }

    private var bluetoothAddress: String? {
        guard let device, let value = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String else { return nil }
        let octets = value.split(separator: ":", omittingEmptySubsequences: false)
        guard octets.count == 6, octets.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) else { return nil }
        return value
    }

    func disconnect(reason: String = "manual") {
        guard let address = bluetoothAddress, let target = device, !disconnecting else { return }
        immersion.setController(device, live: false)
        stopTest()
        disconnecting = true
        log("Bluetooth disconnect requested (\(reason))")
        immersion.afterStoppingOutput { [weak self] in
            let peer = IOBluetoothDevice(addressString: address)
            let result = peer?.isConnected() == true ? peer?.closeConnection() : nil
            DispatchQueue.main.async {
                guard let self, self.device == target else { return }
                if let result {
                    self.log("IOBluetooth closeConnection \(Self.code(result))")
                } else {
                    self.log("IOBluetooth could not resolve an active connection for this HID device.")
                }
                if result == kIOReturnSuccess {
                    self.disconnectedDeadline = self.now + 4
                } else {
                    self.disconnecting = false
                    self.immersion.setController(self.device, live: self.hasLiveInput)
                    self.abortAutomaticDisconnect = true
                }
            }
        }
    }

    func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
        logs.append("\(Date().formatted(date: .omitted, time: .standard))  \(message)")
        if logs.count > 150 { logs.removeFirst(logs.count - 150) }
    }

    private func logOnce(_ message: String, key: String? = nil) {
        if seen.insert(key ?? message).inserted { log(message) }
    }

    private static func code(_ code: IOReturn) -> String {
        String(format: "0x%08X", UInt32(bitPattern: code))
    }

    private static func byte(_ amount: Double) -> UInt8 {
        UInt8((min(max(amount, 0), 1) * 255).rounded())
    }
}
