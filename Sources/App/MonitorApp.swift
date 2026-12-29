import AppKit
import Combine

@MainActor
final class MonitorApplicationDelegate: NSObject, NSApplicationDelegate {
    private let prefs = Preferences()
    private let monitor = MonitorCoordinator()
    private let quotas = AIQuotaService(antigravityClient: .installed())
    private var status: StatusItemController?
    private var subscriptions = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.watches.prepareNotifications()
        status = StatusItemController(prefs: prefs, monitor: monitor, quotas: quotas)
        monitor.setRealtime(prefs.realtime); monitor.setEnergySaving(prefs.energySaving)
        prefs.$showAntigravity.sink { [weak self] enabled in
            self?.quotas.setAntigravityEnabled(enabled)
        }.store(in: &subscriptions)
        monitor.$visibleSurfaces.map { !$0.isEmpty }.removeDuplicates().sink { [weak self] visible in
            self?.quotas.setDashboardVisible(visible)
        }.store(in: &subscriptions)
        monitor.reconcile(prefs.hosts); quotas.configureCredits(prefs.openAICredits); quotas.start()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(claudeDidChange(_:)),
            name: ClaudeStatusLine.changed, object: nil)
        prefs.$openAICredits.dropFirst().sink { [weak self] configuration in
            self?.quotas.configureCredits(configuration)
        }.store(in: &subscriptions)
        prefs.$hosts.dropFirst().sink { [weak self] hosts in self?.monitor.reconcile(hosts) }.store(in: &subscriptions)
        prefs.$energySaving.dropFirst().sink { [weak self] value in self?.monitor.setEnergySaving(value) }.store(in: &subscriptions)
        prefs.$realtime.dropFirst().sink { [weak self] value in self?.monitor.setRealtime(value) }.store(in: &subscriptions)
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.monitor.suspend(); self?.quotas.stop() }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.monitor.resume(); self?.quotas.start() }
        })
    }
    @objc private func claudeDidChange(_ notification: Notification) {
        Task { await quotas.refreshClaude() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        status?.shutdown(); quotas.stop(); monitor.shutdown()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll(); subscriptions.removeAll()
    }
}

@main struct MonitorApp {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--claude-statusline" {
            ClaudeStatusLine.capture(passthrough: CommandLine.arguments.contains("--passthrough"))
            return
        }
        // Launch Services can start the same bundle from both dist and ~/Applications.
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: {
               $0.processIdentifier != getpid() && !$0.isTerminated && $0.activationPolicy == .accessory
           }) { return }
        let application = NSApplication.shared
        let delegate = MonitorApplicationDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
        withExtendedLifetime(delegate) {}
    }
}
