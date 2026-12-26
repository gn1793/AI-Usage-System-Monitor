import AppKit
import SwiftUI

@MainActor
final class DashboardWindowManager: NSObject, NSWindowDelegate {
    static let shared = DashboardWindowManager()
    private var window: NSWindow?
    private weak var monitor: MonitorCoordinator?
    private var screenObserver: NSObjectProtocol?
    private var autoHeight = true
    private let frameName = "AIUsageSystemMonitorDashboard"

    func show(prefs: Preferences, monitor: MonitorCoordinator, quotas: AIQuotaService) {
        self.monitor = monitor
        if window == nil {
            let view = Dashboard(surface: "expanded") { [weak self] height in
                Task { @MainActor in self?.fit(height) }
            }.environmentObject(prefs).environmentObject(monitor).environmentObject(quotas)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Preferences.defaultWidth,
                                                       height: Preferences.defaultHeight),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "AI Usage & System Monitor"
            let content = NSHostingView(rootView: view)
            content.sizingOptions = []
            window.contentView = content
            window.isReleasedWhenClosed = false; window.delegate = self
            autoHeight = !window.setFrameUsingName(frameName)
            if autoHeight { window.center() } else { window.setFrameAutosaveName(frameName) }
            self.window = window
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.constrain() }
            }
        }
        constrain()
        monitor.setSurface("expanded", visible: true)
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    private func constrain() {
        guard let window, let screen = WindowGeometry.screen(for: window.frame) else { return }
        window.contentMinSize = WindowGeometry.minimumSize(on: screen, titleBar: 28)
        window.setFrame(WindowGeometry.constrain(window.frame, to: screen.visibleFrame), display: window.isVisible)
    }
    private func fit(_ height: CGFloat) {
        guard autoHeight, let window, !window.inLiveResize, !window.styleMask.contains(.fullScreen),
              let screen = WindowGeometry.screen(for: window.frame) else { return }
        let bar = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let frame = WindowGeometry.fittingHeight(max(height, window.contentMinSize.height) + bar,
                                                 frame: window.frame, visible: screen.visibleFrame)
        if window.frame != frame { window.setFrame(frame, display: window.isVisible) }
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, autoHeight else { return }
        autoHeight = false
        window.setFrameAutosaveName(frameName)
        window.saveFrame(usingName: frameName)
    }
    func windowDidChangeScreen(_ notification: Notification) { constrain() }
    func windowDidMiniaturize(_ notification: Notification) { monitor?.setSurface("expanded", visible: false) }
    func windowDidDeminiaturize(_ notification: Notification) { monitor?.setSurface("expanded", visible: true) }
    func windowWillClose(_ notification: Notification) {
        monitor?.setSurface("expanded", visible: false)
        // Keep at most one native window; release the entire hidden SwiftUI tree.
        window?.contentView = nil; window = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }; screenObserver = nil
    }
}
