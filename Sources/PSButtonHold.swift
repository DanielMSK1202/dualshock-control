import Foundation

struct PSButtonHold {
    static let duration: TimeInterval = 3
    private var started: TimeInterval?
    private var lastReport: TimeInterval?
    private var sawRelease = false

    mutating func update(pressed: Bool, at time: TimeInterval) -> Bool {
        if let lastReport, time - lastReport > 0.5 {
            started = nil
            sawRelease = false
        }
        lastReport = time

        guard pressed else {
            started = nil
            sawRelease = true
            return false
        }
        // A PS press used to wake the controller requires a release before it can disconnect.
        guard sawRelease else { return false }
        let start = started ?? time
        started = start
        guard time - start >= Self.duration else { return false }
        sawRelease = false
        return true
    }
}
