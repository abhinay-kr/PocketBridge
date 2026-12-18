import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        appState.start()
    }
}

@main
struct PocketBridgeMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("PocketBridge", systemImage: "arrow.left.arrow.right.circle") {
            MenuBarPopoverView(appState: appDelegate.appState)
        }
        .menuBarExtraStyle(.window)

        Window("Pair New Device", id: "pair") {
            PairingWindowView(appState: appDelegate.appState)
        }
        .windowResizability(.contentSize)
    }
}
