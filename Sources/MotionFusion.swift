import Foundation
import simd

struct MotionFusion {
    private(set) var orientation = simd_quatf(angle: 0, axis: SIMD3(1, 0, 0))
    private(set) var calibrated = false
    private var bias = SIMD3<Float>.zero
    private var gravity = SIMD3<Float>.zero
    private var lastTime: TimeInterval?
    private var samples: Float = 0
    private var restingMagnitude: Float = 0

    mutating func update(rate: SIMD3<Float>, acceleration: SIMD3<Float>, time: TimeInterval) {
        let previous = lastTime
        guard previous != time else { return }
        lastTime = time
        let magnitude = simd_length(acceleration)
        let validAcceleration = magnitude.isFinite && magnitude > 0.08
        let speed = simd_length(rate)
        guard speed.isFinite else { return }
        if !calibrated {
            guard validAcceleration, speed < 0.34 else {
                samples = 0
                bias = .zero
                gravity = .zero
                restingMagnitude = 0
                return
            }
            bias += rate
            gravity += acceleration / magnitude
            restingMagnitude += magnitude
            samples += 1
            guard samples >= 25 else { return }
            bias /= samples
            restingMagnitude /= samples
            gravity = simd_normalize(gravity)
            calibrated = true
            return
        }
        guard let previous, time - previous > 0, time - previous < 0.12 else { return }
        let dt = Float(time - previous)
        var velocity = rate - bias
        // Some pads scale their accelerometer differently. Reject relative outliers
        // for gravity correction while continuing to integrate the calibrated gyro.
        if validAcceleration, (0.78...1.22).contains(magnitude / restingMagnitude) {
            let estimated = orientation.inverse.act(gravity)
            velocity += simd_cross(acceleration / magnitude, estimated) * 1.9
        }
        let angularSpeed = simd_length(velocity)
        if angularSpeed > 0.002 {
            let increment = simd_quatf(angle: angularSpeed * dt, axis: velocity / angularSpeed)
            orientation = simd_normalize(orientation * increment)
        }
    }
}
