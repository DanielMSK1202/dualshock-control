import AppKit
import GameController
import ImageIO
import OSLog
import RealityKit
import SwiftUI
import simd

@MainActor
final class ControllerStudio: ObservableObject {
    enum ViewSide { case front, back }
    @Published private(set) var status = "Loading studio"
    @Published private(set) var motionStatus = "Motion tracking off"
    @Published var tracksMotion = false {
        didSet { resetMotion() }
    }
    private let root = Entity()
    private let rig = Entity()
    private let motionRoot = Entity()
    private var parts: [String: Entity] = [:]
    private var rest: [String: Transform] = [:]
    private var lenses: [ModelEntity] = []
    private var dots: [ModelEntity] = []
    private var light: SIMD3<Float>?
    private var subscription: EventSubscription?
    private var motion = MotionFusion()
    private weak var activatedSensor: GCMotion?
    private var yaw: Float = -0.16
    private var pitch: Float = 0.26
    private var zoom: Float = 1
    private var framing: Float = 1
    private var dragOrigin: SIMD2<Float>?
    private var zoomOrigin: Float?
    private var inputWasPresent = false
    private var seenInputs = Set<String>()
    private var countedFrames = 0
    private var measuredTime: TimeInterval = 0
    private var didMeasure = false
    private let logger = Logger(subsystem: "local.dualshock.control", category: "studio")

    private static let buttons: [(PadButton, String)] = [
        (.cross, "Cross"), (.circle, "Circle"), (.square, "Square"), (.triangle, "Triangle"),
        (.up, "DPadUp"), (.right, "DPadRight"), (.down, "DPadDown"), (.left, "DPadLeft"),
        (.share, "Share"), (.options, "Options"), (.ps, "PS"), (.touchpad, "Touchpad"),
        (.l1, "L1"), (.r1, "R1")
    ]

    func attach(to content: inout RealityViewCameraContent, readings: InputReadings) async {
        guard Bundle.main.url(forResource: "Controller", withExtension: "usdz") != nil else {
            status = "The 3D model is available only in builds with a local model asset."
            return
        }
        do {
            if parts.isEmpty { try await load() }
            guard !Task.isCancelled else { return }
            content.camera = .virtual
            content.add(root)
            content.renderingEffects.motionBlur = .disabled
            content.renderingEffects.cameraGrain = .disabled
            content.renderingEffects.depthOfField = .disabled
            subscription?.cancel()
            subscription = content.subscribe(to: SceneEvents.Update.self) { [weak self, weak readings] event in
                MainActor.assumeIsolated {
                    guard let readings else { return }
                    self?.update(readings, deltaTime: event.deltaTime)
                }
            }
            status = ""
            logger.info("RealityView mounted with \(self.parts.count) rig nodes")
        } catch is CancellationError {
            return
        } catch {
            status = "The controller model could not be loaded."
            logger.error("Studio load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func pause() {
        subscription?.cancel()
        subscription = nil
        releaseMotionSensor()
        root.removeFromParent()
        countedFrames = 0
        measuredTime = 0
        didMeasure = false
        logger.info("RealityView paused")
    }

    func show(_ side: ViewSide, animated: Bool = false) {
        yaw = side == .front ? -0.16 : .pi - 0.16
        pitch = side == .front ? 0.26 : 0.22
        positionModel(animated: animated)
    }

    func resetView() {
        zoom = 1
        show(.front)
        resetMotion()
    }

    func resetMotion() {
        if !tracksMotion { releaseMotionSensor() }
        motion = MotionFusion()
        motionRoot.orientation = simd_quatf(angle: 0, axis: SIMD3(1, 0, 0))
        motionStatus = tracksMotion ? "Hold still to calibrate" : "Motion tracking off"
    }

    func orbit(_ translation: CGSize) {
        let start = dragOrigin ?? SIMD2(yaw, pitch)
        dragOrigin = start
        yaw = start.x + Float(translation.width) * 0.008
        pitch = min(1.1, max(-1.1, start.y + Float(translation.height) * 0.008))
        positionModel()
    }

    func endOrbit() { dragOrigin = nil }

    func magnify(_ amount: Double) {
        let start = zoomOrigin ?? zoom
        zoomOrigin = start
        zoom = min(1.45, max(0.65, start * Float(amount)))
        positionModel()
    }

    func endMagnify() { zoomOrigin = nil }

    func fit(in size: CGSize) {
        guard size.height > 0 else { return }
        framing = min(1.08, Float(size.width / size.height) * 0.84)
        positionModel()
    }

    func stepZoom(_ amount: Float) {
        zoom = min(1.45, max(0.65, zoom + amount))
        positionModel()
    }

    private func load() async throws {
        let asset = try await Entity(named: "Controller", in: .main)
        let names = Self.buttons.map(\.1) + ["L2", "R2", "LeftStick", "RightStick"]
        var loadedParts: [String: Entity] = [:]
        for name in names {
            guard let part = asset.findEntity(named: name) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Missing mesh pivot \(name)"])
            }
            loadedParts[name] = part
        }
        parts = loadedParts
        rest = parts.mapValues(\.transform)

        motionRoot.addChild(asset)
        rig.addChild(motionRoot)
        root.addChild(rig)
        positionModel()

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 33
        camera.camera.near = 0.015
        camera.camera.far = 4
        camera.look(at: .zero, from: SIMD3(0, 0.026, 0.31), relativeTo: nil)
        root.addChild(camera)

        for (name, position, intensity) in [
            ("SoftKey", SIMD3<Float>(-0.20, 0.26, 0.28), Float(2800)),
            ("Edge", SIMD3<Float>(0.22, 0.14, -0.21), Float(1520)),
            ("Fill", SIMD3<Float>(0.16, -0.06, 0.18), Float(730))
        ] {
            let lamp = DirectionalLight()
            lamp.name = name
            lamp.light.intensity = intensity
            lamp.look(at: .zero, from: position, relativeTo: nil)
            root.addChild(lamp)
        }

        if let url = Bundle.main.url(forResource: "Studio", withExtension: "hdr"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
           let lighting = try? await EnvironmentResource(equirectangular: image, withName: "Studio") {
            let ibl = Entity()
            ibl.components.set(ImageBasedLightComponent(source: .single(lighting), intensityExponent: -0.72))
            root.addChild(ibl)
            asset.components.set(ImageBasedLightReceiverComponent(imageBasedLight: ibl))
        }

        if let shadowURL = Bundle.main.url(forResource: "SoftShadow", withExtension: "png"),
           let texture = try? await TextureResource(contentsOf: shadowURL) {
            var material = UnlitMaterial()
            material.color = .init(texture: .init(texture))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            let shadow = ModelEntity(mesh: .generatePlane(width: 0.25, depth: 0.15), materials: [material])
            shadow.position = SIMD3(0, -0.064, 0.019)
            root.addChild(shadow)
        }

        for name in ["LightBar", "FrontLightWindow"] {
            if let lens = asset.findEntity(named: name) { lenses += meshes(in: lens) }
        }
        if let touchpad = parts["Touchpad"] {
            let dotMaterial = UnlitMaterial(color: NSColor(srgbRed: 0.42, green: 0.74, blue: 1, alpha: 1))
            for _ in 0..<2 {
                let dot = ModelEntity(mesh: .generateSphere(radius: 0.0016), materials: [dotMaterial])
                dot.isEnabled = false
                touchpad.addChild(dot)
                dots.append(dot)
            }
        }
        applyLight(nil)
    }

    private func positionModel(animated: Bool = false) {
        rig.stopAllAnimations()
        let orientation = simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
            * simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        let pose = Transform(scale: SIMD3(repeating: zoom * framing), rotation: orientation, translation: .zero)
        if animated {
            rig.move(to: pose, relativeTo: rig.parent, duration: 0.24, timingFunction: .easeInOut)
        } else {
            rig.transform = pose
        }
    }

    private func meshes(in entity: Entity) -> [ModelEntity] {
        (entity as? ModelEntity).map { [$0] } ?? entity.children.flatMap(meshes(in:))
    }

    private func update(_ readings: InputReadings, deltaTime: TimeInterval) {
        if !didMeasure {
            countedFrames += 1
            measuredTime += deltaTime
            if measuredTime >= 3 {
                logger.info("RealityView update cadence: \(Double(self.countedFrames) / self.measuredTime, format: .fixed(precision: 1)) Hz")
                didMeasure = true
            }
        }

        let input = readings.renderInput
        if input != nil || inputWasPresent {
            for (button, name) in Self.buttons {
                let pressed = input?.buttons.contains(button) == true
                switch button {
                case .up, .down, .left, .right:
                    let vertical: Float = (input?.buttons.contains(.down) == true ? 0.09 : 0)
                        - (input?.buttons.contains(.up) == true ? 0.09 : 0)
                    let horizontal: Float = (input?.buttons.contains(.right) == true ? 0.09 : 0)
                        - (input?.buttons.contains(.left) == true ? 0.09 : 0)
                    move(name, tilt: vertical, swivel: horizontal)
                case .l1, .r1:
                    move(name, tilt: pressed ? 0.11 : 0)
                case .touchpad:
                    move(name, tilt: pressed ? 0.065 : 0)
                default:
                    move(name, depth: pressed ? 0.00115 : 0)
                }
                if pressed { reportOnce("button \(name)") }
            }
            for (i, name) in ["L2", "R2"].enumerated() {
                let analog = Float(input?.triggers[i] ?? 0)
                let pressed = input?.buttons.contains(i == 0 ? .l2 : .r2) == true
                let travel: Float = analog > 0 ? analog : (pressed ? 1 : 0)
                move(name, tilt: -travel * 0.279)
                if analog > 0.08 { reportOnce("analog \(name)") }
                else if pressed { reportOnce("digital \(name)") }
            }
            for (i, name) in ["LeftStick", "RightStick"].enumerated() {
                let x = Float(input?.sticks[i * 2] ?? 0), y = Float(input?.sticks[i * 2 + 1] ?? 0)
                let clicked = input?.buttons.contains(i == 0 ? .l3 : .r3) == true
                move(name, depth: clicked ? 0.001 : 0, tilt: y * 0.332, swivel: x * 0.332)
                if abs(x) + abs(y) > 0.12 { reportOnce(name) }
            }
            let contacts = readings.renderTouches
            for (i, dot) in dots.enumerated() {
                dot.isEnabled = i < contacts.count
                if i < contacts.count {
                    let touch = contacts[i]
                    dot.position = SIMD3((Float(touch.x) / 1919 - 0.5) * 0.049,
                                         -0.0029, -0.002 - Float(touch.y) / 941 * 0.027)
                    reportOnce("touch surface")
                }
            }
        }
        inputWasPresent = input != nil
        let requestedLight = input != nil ? readings.light : nil
        if light != requestedLight { applyLight(requestedLight) }
        if tracksMotion { updateMotion(readings) }
    }

    private func move(_ name: String, depth: Float = 0, tilt: Float = 0, swivel: Float = 0) {
        guard let entity = parts[name], var pose = rest[name] else { return }
        // The USDZ maps Blender Z-up at its root. Mesh pivots remain in source space.
        pose.translation.y += depth
        if tilt != 0 || swivel != 0 {
            pose.rotation *= simd_quatf(angle: tilt, axis: SIMD3(1, 0, 0))
                * simd_quatf(angle: swivel, axis: SIMD3(0, 0, 1))
        }
        if entity.transform != pose { entity.transform = pose }
    }

    private func applyLight(_ rgb: SIMD3<Float>?) {
        light = rgb
        let c = rgb ?? .zero
        let tone = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: rgb == nil ? NSColor(white: 0.27, alpha: 1) : tone)
        material.roughness = .init(floatLiteral: 0.23)
        material.emissiveColor = .init(color: tone)
        material.emissiveIntensity = 1.6
        for lens in lenses { lens.model?.materials = [material] }
        if rgb != nil { reportOnce("applied RGB") }
    }

    private func updateMotion(_ readings: InputReadings) {
        guard let sensor = readings.nativeMotion, sensor.hasRotationRate else {
            if motionStatus != "Calibrated motion unavailable" { motionStatus = "Calibrated motion unavailable" }
            return
        }
        if sensor.sensorsRequireManualActivation && !sensor.sensorsActive && activatedSensor !== sensor {
            releaseMotionSensor()
            activatedSensor = sensor
            sensor.sensorsActive = true
        }
        let rate = sensor.rotationRate
        let gravity = sensor.hasGravityAndUserAcceleration ? sensor.gravity : sensor.acceleration
        motion.update(rate: SIMD3(Float(rate.x), Float(rate.y), Float(rate.z)),
                      acceleration: SIMD3(Float(gravity.x), Float(gravity.y), Float(gravity.z)),
                      time: readings.sampleTime)
        let state = motion.calibrated ? "Motion tracking active" : "Hold still to calibrate"
        if state != motionStatus { motionStatus = state }
        if motion.calibrated {
            motionRoot.orientation = motion.orientation
            if abs(motion.orientation.real) < 0.999 { reportOnce("calibrated orientation") }
        }
    }

    private func releaseMotionSensor() {
        activatedSensor?.sensorsActive = false
        activatedSensor = nil
    }

    private func reportOnce(_ part: String) {
        if seenInputs.insert(part).inserted {
            logger.info("Live hardware input drove \(part, privacy: .public)")
        }
    }
}
