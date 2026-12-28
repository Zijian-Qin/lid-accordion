import AppKit
import SwiftUI

/// Installs local key monitors so notes can be played regardless of which control
/// currently has focus. Events are only consumed when the instrument uses them.
struct KeyEventMonitor: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.model = model
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        weak var model: AppModel?
        private var keyDownMonitor: Any?
        private var keyUpMonitor: Any?
        private var observers: [NSObjectProtocol] = []

        init(model: AppModel) {
            self.model = model
        }

        deinit {
            uninstall()
        }

        func install() {
            guard keyDownMonitor == nil else { return }

            keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let model = self.model else { return event }
                let blocking = event.modifierFlags.intersection([.command, .control, .option])
                if !blocking.isEmpty { return event }
                let consumed = model.handleKeyDown(event.keyCode, isRepeat: event.isARepeat)
                return consumed ? nil : event
            }

            keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
                guard let self, let model = self.model else { return event }
                let consumed = model.handleKeyUp(event.keyCode)
                return consumed ? nil : event
            }

            let resignActive = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.model?.releaseAllInput()
            }
            let resignKey = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.model?.releaseAllInput()
            }
            observers = [resignActive, resignKey]
        }

        func uninstall() {
            if let keyDownMonitor {
                NSEvent.removeMonitor(keyDownMonitor)
                self.keyDownMonitor = nil
            }
            if let keyUpMonitor {
                NSEvent.removeMonitor(keyUpMonitor)
                self.keyUpMonitor = nil
            }
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }
    }
}

/// Configures the borderless-looking window: draggable from empty background,
/// hidden title, paper-coloured base so resizing never flashes black.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ConfigView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ConfigView: NSView {
        private var configured = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !configured, let window else { return }
            configured = true
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isOpaque = true
            window.backgroundColor = .white
            window.hasShadow = true
        }
    }
}
