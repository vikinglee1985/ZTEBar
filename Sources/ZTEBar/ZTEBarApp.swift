import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(monitor: DeviceMonitor, settings: AppSettings) {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hostingController = NSHostingController(
            rootView: SettingsView(monitor: monitor, settings: settings)
        )
        let win = NSWindow(contentViewController: hostingController)
        win.title = "ZTEBar 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let monitor: DeviceMonitor
    private let settings: AppSettings
    private let settingsWindowController: SettingsWindowController
    private var statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    init(
        monitor: DeviceMonitor,
        settings: AppSettings,
        settingsWindowController: SettingsWindowController
    ) {
        self.monitor = monitor
        self.settings = settings
        self.settingsWindowController = settingsWindowController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        setupStatusItem()
        setupPopover()
        bindUpdates()
        updateStatusItemUI()
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let rootView = PopoverDashboardView(
            monitor: monitor,
            settings: settings,
            onOpenSettings: { [weak self] in
                guard let self else { return }
                self.popover.performClose(nil)
                self.settingsWindowController.show(monitor: self.monitor, settings: self.settings)
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func bindUpdates() {
        monitor.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItemUI()
            }
            .store(in: &cancellables)

        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItemUI()
            }
            .store(in: &cancellables)
    }

    func updateStatusItemUI() {
        let visible = monitor.shouldShowMenuBarExtra
        if statusItem.isVisible != visible {
            statusItem.isVisible = visible
        }
        guard let button = statusItem.button else { return }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

        if let device = monitor.activeDevice {
            let fraction = Double(device.rf.signalBars) / 5.0
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let img = NSImage(
                systemSymbolName: "cellularbars",
                variableValue: fraction,
                accessibilityDescription: "Signal"
            )?.withSymbolConfiguration(symbolConfig)
            img?.isTemplate = true
            button.image = img

            var text: String
            switch settings.menuBarDisplayStyle {
            case .iconOnly:
                text = ""
            case .speedOnly:
                text = " ↓\(ByteFormatters.formatCompactSpeed(device.traffic.downloadBytesPerSec))"
            case .compact:
                if device.battery.hasBattery, let pct = device.battery.percent {
                    let prefix = device.battery.isCharging ? "⚡" : ""
                    text = " \(device.rf.shortNetworkBadge) \(prefix)\(pct)%"
                } else {
                    text = " \(device.rf.shortNetworkBadge)"
                }
            case .compactWithSpeed:
                if device.battery.hasBattery, let pct = device.battery.percent {
                    let prefix = device.battery.isCharging ? "⚡" : ""
                    text = " \(device.rf.shortNetworkBadge) \(prefix)\(pct)%"
                } else {
                    text = " \(device.rf.shortNetworkBadge) ↓\(ByteFormatters.formatCompactSpeed(device.traffic.downloadBytesPerSec))"
                }
            }

            // Optional Mihomo proxy indicator in menu bar
            if settings.enableProxyControl,
               settings.menuBarDisplayStyle != .iconOnly,
               let mihomo = monitor.activeMihomoSnapshot {
                switch settings.menuBarProxyIndicatorStyle {
                case .compactRegionOrMode:
                    if let badge = mihomo.primaryMenuBarBadge {
                        text += " \(badge)"
                    }
                case .nonRuleOnly:
                    if mihomo.mode != .rule {
                        text += " \(mihomo.mode.title)"
                    }
                case .hidden:
                    break
                }
            }

            button.attributedTitle = NSAttributedString(
                string: text,
                attributes: [.font: font]
            )
            if settings.enableProxyControl, let mihomo = monitor.activeMihomoSnapshot {
                button.toolTip = "\(device.displayTitle) · \(device.carrier) \(device.rf.shortNetworkBadge) · Mihomo(\(mihomo.mode.title): \(mihomo.primaryExitDisplayName))"
            } else {
                button.toolTip = "\(device.displayTitle) · \(device.carrier) \(device.rf.shortNetworkBadge)"
            }
        } else {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            let img = NSImage(
                systemSymbolName: "antenna.radiowaves.left.and.right.slash",
                accessibilityDescription: "Offline"
            )?.withSymbolConfiguration(symbolConfig)
            img?.isTemplate = true
            button.image = img
            button.attributedTitle = NSAttributedString(string: "", attributes: [.font: font])
            button.toolTip = "ZTEBar · 未连接 U30 Air / F50 Pro"
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillShow(_ notification: Notification) {
        monitor.isPopoverOpen = true
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.isPopoverOpen = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings()
    private lazy var monitor = DeviceMonitor(settings: settings)
    private let settingsWindowController = SettingsWindowController()
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ProcessInfo.processInfo.disableAutomaticTermination("ZTEBar menu bar monitor active")

        statusBarController = StatusBarController(
            monitor: monitor,
            settings: settings,
            settingsWindowController: settingsWindowController
        )
        monitor.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindowController.show(monitor: monitor, settings: settings)
        return true
    }
}

@main
enum ZTEBarMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
