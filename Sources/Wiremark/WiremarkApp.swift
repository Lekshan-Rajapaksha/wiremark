import AppKit
import SwiftUI

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(presentationChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(powerSettingsChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        Monitor.shared.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) { Monitor.shared.presentationChanged() }
    func applicationDidResignActive(_ notification: Notification) { Monitor.shared.presentationChanged() }
    func applicationDidHide(_ notification: Notification) { Monitor.shared.presentationChanged() }
    func applicationDidUnhide(_ notification: Notification) { Monitor.shared.presentationChanged() }

    @objc nonisolated private func presentationChanged(_ notification: Notification) {
        Task { @MainActor in Monitor.shared.presentationChanged() }
    }
    @objc nonisolated private func powerSettingsChanged(_ notification: Notification) {
        Task { @MainActor in Monitor.shared.powerSettingsChanged() }
    }
    @objc nonisolated private func sleep(_ notification: Notification) {
        Task { @MainActor in Monitor.shared.sleep() }
    }
    @objc nonisolated private func wake(_ notification: Notification) {
        Task { @MainActor in Monitor.shared.wake() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await Monitor.shared.finish()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private enum DashboardPresentation: String, Codable, Hashable {
    case main
}

@main
struct WiremarkApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    private let monitor = Monitor.shared
    @AppStorage("menuBarVisible") private var menuBarVisible = true

    var body: some Scene {
        WindowGroup("Wiremark", id: "dashboard", for: DashboardPresentation.self) { _ in
            DashboardWindow()
                .environment(monitor)
                .preferredColorScheme(.dark)
                .frame(minWidth: 940, minHeight: 660)
        } defaultValue: {
            .main
        }
        .defaultSize(width: 1180, height: 804)
        .windowStyle(.hiddenTitleBar)
        .commands { MonitorCommands(monitor: monitor) }

        MenuBarExtra(isInserted: $menuBarVisible) {
            WiremarkMenu().environment(monitor)
        } label: {
            WiremarkMenuLabel().environment(monitor)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MonitorCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var monitor: Monitor

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Dashboard") { openWindow(id: "dashboard", value: DashboardPresentation.main) }
                .keyboardShortcut("n")
        }
        CommandGroup(after: .appInfo) {
            Button(monitor.paused ? "Resume Monitoring" : "Pause Monitoring") {
                monitor.setPaused(!monitor.paused)
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(monitor.preview)
            Button("Refresh Traffic") { monitor.refresh() }
                .keyboardShortcut("r")
        }
    }
}

private struct WiremarkMenuLabel: View {
    @Environment(Monitor.self) private var monitor
    @AppStorage("menuBarIconOnly") private var iconOnly = false

    var body: some View {
        if !iconOnly, !monitor.preview, !monitor.paused, let rates = monitor.menuRates {
            Image(nsImage: Self.drawRates(rates))
                .renderingMode(.template)
                .accessibilityLabel("Wiremark, download \(spokenRate(rates.download)), upload \(spokenRate(rates.upload))")
        } else {
            Image(systemName: "waveform.path").accessibilityLabel("Wiremark")
        }
    }

    private func spokenRate(_ value: String) -> String {
        let units = ["K": "kilobytes", "M": "megabytes", "G": "gigabytes", "T": "terabytes", "P": "petabytes"]
        if let unit = units[String(value.suffix(1))] { return "\(value.dropLast()) \(unit) per second" }
        return value + " bytes per second"
    }

    private static func drawRates(_ rates: Monitor.CompactMenuRates) -> NSImage {
        let image = NSImage(size: NSSize(width: 34, height: 19), flipped: false) { _ in
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
            for (line, direction, y) in [(rates.download, -1.0, 12.7), (rates.upload, 1.0, 4.0)] {
                let string = NSAttributedString(string: line, attributes: attributes)
                string.draw(at: NSPoint(x: 33 - string.size().width, y: y - 4.2))
                let stem = NSBezierPath()
                let tip = y + direction * 2.6
                stem.move(to: NSPoint(x: 3.5, y: y - direction * 2.6))
                stem.line(to: NSPoint(x: 3.5, y: tip))
                stem.move(to: NSPoint(x: 1.1, y: tip - direction * 2.4))
                stem.line(to: NSPoint(x: 3.5, y: tip))
                stem.line(to: NSPoint(x: 5.9, y: tip - direction * 2.4))
                stem.lineWidth = 0.9
                stem.lineCapStyle = .round
                stem.lineJoinStyle = .round
                NSColor.black.setStroke()
                stem.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

private struct WiremarkMenu: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(monitor.preview ? "Wiremark · Preview data" : "Wiremark · \(monitor.interfaceStatus.label)")
        let rates = monitor.preview ? monitor.latest?.total : monitor.latestDeviceRate
        if let rates, monitor.interfaceStatus == .active || monitor.preview {
            Text("Download  \(Display.rate(rates.down))")
            Text("Upload  \(Display.rate(rates.up))")
        }
        if let network = monitor.activeNetworkIDs.first {
            Text(monitor.networkTitle(network))
        }
        Divider()
        Button("Open Dashboard") {
            openWindow(id: "dashboard", value: DashboardPresentation.main)
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(monitor.paused ? "Resume Monitoring" : "Pause Monitoring") {
            monitor.setPaused(!monitor.paused)
        }
        .disabled(monitor.preview)
        Divider()
        Button("Quit Wiremark") { NSApp.terminate(nil) }
    }
}
