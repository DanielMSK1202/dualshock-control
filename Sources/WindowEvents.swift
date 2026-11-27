import AppKit
import SwiftUI

struct WindowVisibility: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) {
        view.changed = { visible = $0 }
        view.report()
    }

    final class Monitor: NSView {
        var changed: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            clear()
            guard let window else { return }
            let center = NotificationCenter.default
            observers = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification].map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    if note.name == NSWindow.willCloseNotification { self?.changed?(false) }
                    else { self?.report() }
                }
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                observers.append(center.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                    self?.report()
                })
            }
            report()
        }

        func report() {
            guard let window else { return }
            let shown = window.isVisible && window.occlusionState.contains(.visible) && !window.isMiniaturized && !NSApp.isHidden
            DispatchQueue.main.async { [weak self] in self?.changed?(shown) }
        }

        private func clear() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        deinit { clear() }
    }
}

struct ScrollZoom: NSViewRepresentable {
    let onZoom: (Float) -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.zoom = onZoom }

    final class Monitor: NSView {
        var zoom: ((Float) -> Void)?
        private var eventMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window == window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                if event.scrollingDeltaY != 0 {
                    let gain: Float = event.hasPreciseScrollingDeltas ? 0.003 : 0.045
                    self.zoom?(min(0.18, max(-0.18, Float(event.scrollingDeltaY) * gain)))
                }
                return nil
            }
        }

        private func stop() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
        }

        deinit { stop() }
    }
}
