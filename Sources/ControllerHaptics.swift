import CoreHaptics
import GameController

final class ControllerHaptics {
    private let device: GCDeviceHaptics
    private var engines: [GCHapticsLocality: CHHapticEngine] = [:]
    private var players: [GCHapticsLocality: CHHapticPatternPlayer] = [:]

    init(_ device: GCDeviceHaptics) { self.device = device }

    static func handles(_ controller: GCController?) -> GCDeviceHaptics? {
        guard let haptics = controller?.haptics,
              haptics.supportedLocalities.isSuperset(of: [.leftHandle, .rightHandle]) else { return nil }
        return haptics
    }

    func prepare() throws {
        for locality in [GCHapticsLocality.leftHandle, .rightHandle] { _ = try engine(for: locality) }
    }

    func play(_ pulse: ImmersionPulse) throws {
        var points = [CHHapticParameterCurve.ControlPoint(relativeTime: 0, value: pulse.attack > 0 ? 0.65 : 1)]
        if pulse.attack > 0 { points.append(.init(relativeTime: pulse.attack, value: 1)) }
        points.append(.init(relativeTime: pulse.hold, value: 1))
        points.append(.init(relativeTime: pulse.duration, value: 0))
        let curve = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: points, relativeTime: 0)
        if pulse.peak.x > 0 {
            try play(at: .leftHandle, intensity: pulse.peak.x, duration: pulse.duration, curve: curve)
        }
        if pulse.peak.y > 0 {
            try play(at: .rightHandle, intensity: pulse.peak.y, duration: pulse.duration, curve: curve)
        }
    }

    func play(at locality: GCHapticsLocality, intensity: Double, duration: Double,
              curve: CHHapticParameterCurve? = nil) throws {
        let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity))
        ], relativeTime: 0, duration: duration)
        let pattern = try CHHapticPattern(events: [event], parameterCurves: curve.map { [$0] } ?? [])
        let engine = try engine(for: locality)
        do {
            try start(engine, pattern: pattern, locality: locality)
        } catch {
            // Auto-shutdown or a server reset can invalidate players between pulses.
            try engine.start()
            try start(engine, pattern: pattern, locality: locality)
        }
    }

    private func start(_ engine: CHHapticEngine, pattern: CHHapticPattern, locality: GCHapticsLocality) throws {
        let player = try engine.makePlayer(with: pattern)
        try player.start(atTime: CHHapticTimeImmediate)
        players[locality] = player
    }

    private func engine(for locality: GCHapticsLocality) throws -> CHHapticEngine {
        if let engine = engines[locality] { return engine }
        guard let engine = device.createEngine(withLocality: locality) else { throw CocoaError(.featureUnsupported) }
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        try engine.start()
        engines[locality] = engine
        return engine
    }

    func cancel() {
        players.values.forEach { try? $0.stop(atTime: CHHapticTimeImmediate) }
        players.removeAll()
    }

    func stop() {
        cancel()
        engines.values.forEach { $0.stop(completionHandler: nil) }
        engines.removeAll()
    }
}
