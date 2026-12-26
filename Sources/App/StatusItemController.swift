import AppKit
import SwiftUI
import Combine

final class DashboardPanel: NSPanel {
    static func make(size: NSSize, view: some View) -> DashboardPanel {
        let panel = DashboardPanel(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "AI Usage & System Monitor"
        panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(kind)?.isHidden = true }
        let content = NSHostingView(rootView: view.ignoresSafeArea(.container, edges: .top))
        content.sizingOptions = []
        panel.contentView = content
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }

    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    func handleClick(in window: NSWindow?, statusItemWindow: NSWindow?) {
        // The status item's mouse-up action handles its own toggle.
        if let window, window === self || window.parent === self || window === statusItemWindow { return }
        onDismiss?()
    }
}

@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private let item: NSStatusItem
    private let prefs: Preferences
    private let monitor: MonitorCoordinator
    private let quotas: AIQuotaService
    private var panel: DashboardPanel?
    private var subscriptions = Set<AnyCancellable>()
    private var globalClicks: Any?
    private var localClicks: Any?
    private var screenObserver: NSObjectProtocol?
    private var applyingSize = false
    private var measuredHeight = Preferences.defaultHeight
    private var requestedSize: NSSize {
        NSSize(width: prefs.popupWidth, height: prefs.autoHeight ? measuredHeight : prefs.popupHeight)
    }

    init(prefs: Preferences, monitor: MonitorCoordinator, quotas: AIQuotaService) {
        self.prefs = prefs; self.monitor = monitor; self.quotas = quotas
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = item.button {
            let image = Bundle.main.url(forResource: "MenuCat", withExtension: "png")
                .flatMap { NSImage(contentsOf: $0) } ?? NSImage(named: "MenuCat")
                ?? NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: "Monitor")
            image?.isTemplate = true; image?.size = NSSize(width: 18, height: 18)
            button.image = image; button.toolTip = "AI Usage & System Monitor"
            button.setAccessibilityLabel("AI Usage & System Monitor")
            button.target = self; button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        prefs.$popupHeight.combineLatest(prefs.$popupWidth, prefs.$autoHeight).dropFirst().sink { [weak self] _ in
            guard self?.applyingSize == false else { return }
            Task { @MainActor in self?.adjustForScreen() }
        }.store(in: &subscriptions)
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.adjustForScreen() }
        }
    }

    @objc private func toggle() {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            hide()
            showMenu()
            return
        }
        if panel?.isVisible == true { hide() } else { show() }
    }
    private func showMenu() {
        guard let button = item.button else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "대시보드 열기", action: #selector(openDashboard), keyEquivalent: "").target = self
        let realtime = menu.addItem(withTitle: "실시간 모드", action: #selector(toggleRealtime), keyEquivalent: "")
        realtime.target = self
        realtime.state = prefs.realtime ? .on : .off
        menu.addItem(withTitle: "설정", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }
    @objc private func openDashboard() {
        DashboardWindowManager.shared.show(prefs: prefs, monitor: monitor, quotas: quotas)
    }
    @objc private func openSettings() {
        SettingsWindowManager.shared.show(prefs: prefs, monitor: monitor, quotas: quotas)
    }
    @objc private func toggleRealtime() { prefs.realtime.toggle() }

    private func show() {
        if panel == nil {
            let view = Dashboard { [weak self] height in
                Task { @MainActor in self?.fit(height) }
            }.environmentObject(prefs).environmentObject(monitor).environmentObject(quotas)
            let panel = DashboardPanel.make(size: requestedSize, view: view)
            panel.delegate = self; panel.onDismiss = { [weak self] in self?.hide() }
            self.panel = panel
        }
        applySize(requestedSize)
        positionBelowStatusItem()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        monitor.setSurface("popup", visible: true)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClicks = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        localClicks = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                self?.panel?.handleClick(in: event.window, statusItemWindow: self?.item.button?.window)
            }
            return event
        }
    }
    private func fit(_ height: CGFloat) {
        measuredHeight = max(Preferences.heightRange.lowerBound, height)
        guard prefs.autoHeight, let panel, panel.isVisible, !panel.inLiveResize,
              let screen = panel.screen ?? item.button?.window?.screen else { return }
        let frame = WindowGeometry.fittingHeight(measuredHeight, frame: panel.frame, visible: screen.visibleFrame)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }
    func hide() {
        if let globalClicks { NSEvent.removeMonitor(globalClicks); self.globalClicks = nil }
        if let localClicks { NSEvent.removeMonitor(localClicks); self.localClicks = nil }
        guard monitor.visibleSurfaces.contains("popup") else { return }
        monitor.setSurface("popup", visible: false)
        panel?.orderOut(nil)
    }
    private func applySize(_ size: NSSize) {
        guard !applyingSize, let panel else { return }
        applyingSize = true
        defer { applyingSize = false }
        let screen = item.button?.window?.screen ?? panel.screen ?? NSScreen.main
        if let screen {
            panel.contentMinSize = WindowGeometry.minimumSize(on: screen)
            panel.maxSize = screen.visibleFrame.size
        }
        panel.setContentSize(size)
        if let screen { panel.setFrame(WindowGeometry.constrain(panel.frame, to: screen.visibleFrame), display: panel.isVisible) }
    }
    private func positionBelowStatusItem() {
        guard let panel, let button = item.button, let buttonWindow = button.window else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var frame = panel.frame
        frame.origin = NSPoint(x: anchor.midX - frame.width / 2, y: anchor.minY - frame.height - 5)
        if let screen = buttonWindow.screen ?? NSScreen.main { frame = WindowGeometry.constrain(frame, to: screen.visibleFrame) }
        panel.setFrame(frame, display: false)
    }
    private func adjustForScreen() {
        applySize(requestedSize)
        if panel?.isVisible == true { positionBelowStatusItem() }
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel, !applyingSize else { return }
        applyingSize = true
        prefs.savePanelSize(panel.contentRect(forFrameRect: panel.frame).size)
        applyingSize = false
        adjustForScreen()
    }
    func windowDidResignKey(_ notification: Notification) { hide() }
    func windowWillClose(_ notification: Notification) { hide() }
    func shutdown() {
        hide(); subscriptions.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.contentView = nil; panel = nil
        NSStatusBar.system.removeStatusItem(item)
    }
}
