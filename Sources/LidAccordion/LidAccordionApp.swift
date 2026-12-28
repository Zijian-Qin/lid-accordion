import AppKit
import Darwin
import SwiftUI

@main
struct LidAccordionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("手风琴", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 738)
                .preferredColorScheme(.light)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1140, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var instanceLockFD: Int32 = -1

    func applicationWillFinishLaunching(_ notification: Notification) {
        // An instrument should never run twice: two instances would both open the
        // lid sensor and both play audio. A POSIX file lock closes the race even
        // when two copies are launched at the same instant.
        let lockPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("io.github.zijian-qin.lid-accordion.lock")
        let fd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        if fd >= 0 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                instanceLockFD = fd
            } else {
                close(fd)
                if let bundleID = Bundle.main.bundleIdentifier,
                   let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                       .first(where: { $0.processIdentifier != getpid() }) {
                    existing.activate(options: [.activateAllWindows])
                }
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if instanceLockFD >= 0 {
            flock(instanceLockFD, LOCK_UN)
            close(instanceLockFD)
            instanceLockFD = -1
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The instrument's paper/wine palette is intentionally light; keep menus
        // and system-provided chrome in the same key.
        NSApp.appearance = NSAppearance(named: .aqua)
    }
}
