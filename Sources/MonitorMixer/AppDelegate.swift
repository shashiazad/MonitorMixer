import AppKit
import ApplicationServices
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var status: NSStatusItem!
    private var controlsPopover: NSPopover!
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var rescanWork: DispatchWorkItem?
    private var statusCancellables: Set<AnyCancellable> = []
    private var outsideClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "org.monitormixer.MonitorMixer").count > 1 {
            NSApp.terminate(nil); return
        }
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self
        status.button?.action = #selector(toggleControlsPopover(_:))
        bindLiveStatusValues()
        controlsPopover = NSPopover()
        controlsPopover.behavior = .transient
        let controlsController = NSHostingController(rootView: StatusControlsView(
            model: model,
            onSettings: { [weak self] in
                self?.controlsPopover.close()
                self?.openSettings()
            },
            onRescan: { [weak self] in
                self?.controlsPopover.close()
                self?.model.rescan()
            },
            onQuit: { [weak self] in
                self?.controlsPopover.close()
                NSApp.terminate(nil)
            }
        ))
        controlsController.view.wantsLayer = true
        controlsController.view.layer?.backgroundColor = NSColor.clear.cgColor
        controlsPopover.contentViewController = controlsController
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isStatusButtonClick else { return }
                self.controlsPopover.close()
            }
        }
        model.onStatus = { [weak self] _, _ in self?.refreshStatusItem() }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRescan() }
        })
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRescan() }
            })
        }
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.invalidateForDisplayChange() }
        })
        model.start()
        // Open the window on first run / when setup is incomplete; otherwise start
        // quietly in the menu bar. The combined status item opens the popover.
        if !AXIsProcessTrusted() { openSettings() }
    }
    private var isStatusButtonClick: Bool {
        guard let button = status.button, let window = button.window else { return false }
        let point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return button.bounds.contains(button.convert(point, from: nil))
    }
    private func bindLiveStatusValues() {
        model.$volumeSliderValue.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStatusItem() }
        }.store(in: &statusCancellables)
        model.$brightnessSliderValue.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStatusItem() }
        }.store(in: &statusCancellables)
    }
    private func refreshStatusItem() {
        let monitor = model.selected
        let brightness = monitor?.brightnessPercent == nil
            ? nil : Int(model.brightnessSliderValue.rounded())
        let volume = monitor == nil ? nil : Int(model.volumeSliderValue.rounded())
        status.button?.image = combinedStatusImage(
            brightness: brightness,
            volume: volume,
            muted: model.isMutedForDisplay
        )
        status.button?.toolTip = monitor.map {
            "MonitorMixer · \($0.name) · brightness \(brightness.map(String.init) ?? "—")% · volume \(volume.map(String.init) ?? "—")%"
        } ?? "MonitorMixer · Open settings for diagnostics"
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
    private func combinedStatusImage(brightness: Int?, volume: Int?, muted: Bool) -> NSImage {
        let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let brightnessSymbol = NSImage(systemSymbolName: "sun.max",
                                       accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfiguration)
        let volumeSymbol = NSImage(systemSymbolName: muted ? "speaker.slash" : "speaker.wave.2",
                                   accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfiguration)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let brightnessText = NSAttributedString(string: brightness.map { "\($0)%"} ?? "—", attributes: attributes)
        let volumeText = NSAttributedString(string: volume.map { "\($0)%"} ?? "—", attributes: attributes)
        let symbolWidth: CGFloat = 15
        let spacing: CGFloat = 3
        let width = symbolWidth + brightnessText.size().width + spacing * 3
            + symbolWidth + volumeText.size().width
        let height: CGFloat = 18
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        var x: CGFloat = 0
        let symbolRect = NSRect(x: x, y: 2, width: symbolWidth, height: 14)
        brightnessSymbol?.draw(in: symbolRect)
        x += symbolWidth + spacing
        brightnessText.draw(at: NSPoint(x: x, y: 2))
        x += brightnessText.size().width + spacing * 2
        volumeSymbol?.draw(in: NSRect(x: x, y: 2, width: symbolWidth, height: 14))
        x += symbolWidth + spacing
        volumeText.draw(at: NSPoint(x: x, y: 2))
        image.unlockFocus()
        image.isTemplate = true
        return image
    }
    @objc private func toggleControlsPopover(_ sender: NSStatusBarButton) {
        if controlsPopover.isShown {
            controlsPopover.close()
        } else {
            controlsPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: {
            $0.scheme == "monitormixer" && $0.host == "settings"
        }) else { return }
        openSettings()
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        model.tap.stop()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
