import AppKit
import ApplicationServices
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var status: NSStatusItem!
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var rescanWork: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "org.monitormixer.MonitorMixer").count > 1 {
            NSApp.terminate(nil); return
        }
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: "MonitorMixer")
        status.button?.title = " —"
        let menu = NSMenu()
        let settings = NSMenuItem(title: "MonitorMixer Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self; menu.addItem(settings)
        let rescan = NSMenuItem(title: "Rescan displays", action: #selector(rescan), keyEquivalent: "r")
        rescan.target = self; menu.addItem(rescan)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit MonitorMixer", action: #selector(quit), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit)
        status.menu = menu
        model.onStatus = { [weak self] monitor, active in
            guard let self else { return }
            let muted = self.model.isMutedForDisplay
            self.status.button?.title = active ? (muted ? " Muted" : " \(monitor?.percent ?? 0)%") : " —"
            self.status.button?.image = NSImage(systemSymbolName: muted ? "speaker.slash" : "speaker.wave.2", accessibilityDescription: "MonitorMixer")
            self.status.button?.toolTip = active ? "MonitorMixer · \(monitor?.name ?? "")" : "MonitorMixer · Open settings for diagnostics"
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.scheduleRescan() })
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in self?.scheduleRescan() })
        }
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.model.invalidateForDisplayChange() })
        model.start()
        // Open the window on first run / when setup is incomplete; otherwise start
        // quietly in the menu bar. The speaker icon always opens Settings on click.
        if !AXIsProcessTrusted() { openSettings() }
    }
    private func scheduleRescan() {
        model.invalidateForDisplayChange()
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.model.rescan() }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
    @objc private func openSettings() {
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: controller)
            window.title = "MonitorMixer"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.setContentSize(NSSize(width: 620, height: 710))
            window.isReleasedWhenClosed = false
            window.center(); self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func rescan() { model.rescan() }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model.tap.stop()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
