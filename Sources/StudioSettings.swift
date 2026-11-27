import SwiftUI

struct ControllerProfile: Codable, Identifiable {
    var id = UUID()
    let name: String
    let rgb: Int
    let brightness: Double
    let left: Double
    let right: Double
}

final class StudioSettings: ObservableObject {
    static let swatches = [0x5F91FF, 0xF8FBFF, 0xF56468, 0x42E0AB, 0xBB8AFA, 0xFFB65E]
    @Published var rgb: Int { didSet { defaults.set(rgb, forKey: "studioRGB") } }
    @Published var brightness: Double { didSet { defaults.set(brightness, forKey: "brightness") } }
    @Published var left: Double { didSet { defaults.set(left, forKey: "leftMotor") } }
    @Published var right: Double { didSet { defaults.set(right, forKey: "rightMotor") } }
    @Published private(set) var profiles: [ControllerProfile] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(profiles), forKey: "studioProfiles") }
    }
    private let defaults = UserDefaults.standard

    init() {
        rgb = defaults.object(forKey: "studioRGB") as? Int ?? Self.swatches[0]
        brightness = defaults.object(forKey: "brightness") as? Double ?? 0.8
        left = defaults.object(forKey: "leftMotor") as? Double ?? 0.6
        right = defaults.object(forKey: "rightMotor") as? Double ?? 0.6
        if let data = defaults.data(forKey: "studioProfiles") {
            profiles = (try? JSONDecoder().decode([ControllerProfile].self, from: data)) ?? []
        }
    }

    var color: Binding<Color> {
        Binding(get: { Self.color(self.rgb) }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            self.rgb = channels.reduce(0) { ($0 << 8) | Int((min(1, max(0, $1)) * 255).rounded()) }
        })
    }

    static func color(_ rgb: Int) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    func save(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let profile = ControllerProfile(name: name, rgb: rgb, brightness: brightness, left: left, right: right)
        if let i = profiles.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            profiles[i] = profile
        } else {
            profiles.append(profile)
        }
    }

    func load(_ profile: ControllerProfile) {
        rgb = profile.rgb
        brightness = profile.brightness
        left = profile.left
        right = profile.right
    }

    func remove(_ profile: ControllerProfile) { profiles.removeAll { $0.id == profile.id } }
}

struct ProfileView: View {
    @ObservedObject var settings: StudioSettings
    let apply: () -> Void
    private var name = State(initialValue: "")
    private var current = State<UUID?>(initialValue: nil)

    var body: some View {
        inspectorGroup("Saved setups") {
            if settings.profiles.isEmpty {
                Text("Save the current light color, brightness, and motor levels.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(settings.profiles) { profile in
                HStack(spacing: 8) {
                    Circle().fill(StudioSettings.color(profile.rgb)).frame(width: 10, height: 10)
                    Button(profile.name) {
                        settings.load(profile)
                        current.wrappedValue = profile.id
                        apply()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Load \(profile.name)")
                    if current.wrappedValue == profile.id {
                        Image(systemName: "checkmark").font(.caption).accessibilityLabel("Loaded")
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button("Delete profile", role: .destructive) { settings.remove(profile) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Options for \(profile.name)")
                }
            }
            TextField("Profile name", text: name.projectedValue)
                .onSubmit(save)
            Button("Save current settings", action: save)
                .disabled(name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func save() {
        settings.save(name.wrappedValue)
        name.wrappedValue = ""
    }
}
