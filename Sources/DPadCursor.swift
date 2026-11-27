import AppKit
import Combine
import IOKit.hid

final class DPadCursor: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var status = ""

    private let manager = IOHIDManagerCreate(nil, 0)
    private var timer: Timer?
    private var source: IOHIDDevice?
    private var direction = CGPoint.zero
    private var lastInput = 0.0
    private var reportSource: IOHIDDevice?
    private var lastReport = 0.0

    private var permissionMessage: String {
        if #available(macOS 27, *) {
            return "Allow DualShock Control in Privacy & Security → Device Control and Data Access, then try again."
        }
        return "Allow DualShock Control in Privacy & Security → Accessibility, then try again."
    }

    func toggle() {
        if enabled {
            stop()
            return
        }

        guard CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
            status = permissionMessage
            return
        }

        let matching = ["USB", "Bluetooth"].map { transport -> [String: Any] in
            [kIOHIDVendorIDKey: 0x054c, kIOHIDProductIDKey: 0x09cc, kIOHIDTransportKey: transport,
             kIOHIDPrimaryUsagePageKey: 1, kIOHIDPrimaryUsageKey: 5]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputReportCallback(manager, { context, rc, sender, type, id, bytes, length in
            guard let context, let sender, rc == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                  length == 10 || length == 64 || length == 78 else { return }
            let owner = Unmanaged<DPadCursor>.fromOpaque(context).takeUnretainedValue()
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let report = Array(UnsafeBufferPointer(start: bytes, count: length))
            owner.receive(device, report: report, id: id)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let owner = Unmanaged<DPadCursor>.fromOpaque(context).takeUnretainedValue()
            if owner.source == device { owner.clearInput() }
            if owner.reportSource == device { owner.waitForInput() }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            stop()
            status = "Controller access failed. Check Input Monitoring in Privacy & Security."
            return
        }
        enabled = true
        waitForInput()
        let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.move() }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    private func receive(_ device: IOHIDDevice, report: [UInt8], id: UInt32) {
        guard enabled, let hat = DS4Report.cursorHat(report, id: id) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastReport = now
        if reportSource != device {
            reportSource = device
            let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String
            status = transport.map { "D-pad ready · \($0)" } ?? "D-pad ready"
        }
        if now - lastInput >= 0.25 { clearInput() }
        guard source == nil || source == device else { return }
        direction = Self.vector(for: hat)
        if direction == .zero {
            clearInput()
        } else {
            source = device
            lastInput = now
        }
    }

    private func move() {
        if reportSource != nil && ProcessInfo.processInfo.systemUptime - lastReport >= 0.6 {
            waitForInput()
        }
        guard direction != .zero else { return }
        guard ProcessInfo.processInfo.systemUptime - lastInput < 0.25 else {
            clearInput()
            return
        }
        guard CGPreflightPostEventAccess() else {
            stop()
            status = permissionMessage
            return
        }
        guard let current = CGEvent(source: nil)?.location else { return }
        let target = CGPoint(x: current.x + direction.x * 8, y: current.y + direction.y * 8)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    static func vector(for hat: UInt8) -> CGPoint {
        let diagonal = CGFloat(1 / Double(2).squareRoot())
        switch hat {
        case 0: return CGPoint(x: 0, y: -1)
        case 1: return CGPoint(x: diagonal, y: -diagonal)
        case 2: return CGPoint(x: 1, y: 0)
        case 3: return CGPoint(x: diagonal, y: diagonal)
        case 4: return CGPoint(x: 0, y: 1)
        case 5: return CGPoint(x: -diagonal, y: diagonal)
        case 6: return CGPoint(x: -1, y: 0)
        case 7: return CGPoint(x: -diagonal, y: -diagonal)
        default: return .zero
        }
    }

    private func clearInput() {
        source = nil
        direction = .zero
        lastInput = 0
    }

    private func waitForInput() {
        reportSource = nil
        lastReport = 0
        status = "Waiting for a USB or Bluetooth D-pad report."
    }

    private func stop() {
        enabled = false
        timer?.invalidate()
        timer = nil
        clearInput()
        reportSource = nil
        lastReport = 0
        status = ""
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}
