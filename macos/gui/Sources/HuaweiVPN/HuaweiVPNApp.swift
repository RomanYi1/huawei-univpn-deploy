import SwiftUI
import AppKit
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct HuaweiVPNApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = VPNStore()
    var body: some Scene {
        WindowGroup("Netinfo VPN") { ContentView().environmentObject(store) }
            .defaultSize(width: 940, height: 680)
            .commands {
                CommandGroup(replacing: .newItem) {}
                CommandMenu("连接") {
                    Button("刷新状态") { Task { await store.refresh() } }.keyboardShortcut("r")
                    Button("断开所选连接") { if let p = store.selected { Task { await store.operate("stop",profile:p) } } }
                        .disabled(store.busy || store.selected.map { !store.isConnected($0) } ?? true)
                }
            }
    }
}
