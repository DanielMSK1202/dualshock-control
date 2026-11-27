import SwiftUI

@main
struct DualShockControlApp: App {
    @StateObject private var controller = Controller()
    @StateObject private var cursor = DPadCursor()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("DualShock Control", id: "studio") {
            StudioWindow(controller: controller, cursor: cursor)
                .frame(minWidth: 850, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1220, height: 750)

        Window("Advanced Bluetooth Lab", id: "bluetooth-lab") {
            BluetoothLab(controller: controller)
                .frame(minWidth: 740, minHeight: 620)
        }
        .defaultSize(width: 880, height: 665)

        MenuBarExtra {
            Text(controller.inputStatus)
            if let level = controller.battery { Text("Battery \(level)%") }
            Divider()
            Button("Open DualShock Control") {
                openWindow(id: "studio")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Advanced Bluetooth Lab") {
                openWindow(id: "bluetooth-lab")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(cursor.enabled ? "Disable D-pad Cursor" : "Enable D-pad Cursor") { cursor.toggle() }
            if !cursor.status.isEmpty { Text(cursor.status) }
            ImmersionMenuToggle(engine: controller.immersion)
            Button("Disconnect Controller") { controller.disconnect() }
                .disabled(!controller.canDisconnect || controller.disconnecting)
            Divider()
            Button("Quit DualShock Control") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Label("DualShock Control", systemImage: controller.hasLiveInput ? "gamecontroller.fill" : "gamecontroller")
        }
    }
}

extension Controller {
    var inputStatus: String {
        if hasLiveInput { return "Controller input active" }
        return connected ? "Waiting for controller input" : "Controller input disconnected"
    }
}
