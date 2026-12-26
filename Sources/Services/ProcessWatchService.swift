import Combine
import Foundation
import UserNotifications

struct ProcessKey: Hashable, Identifiable, Sendable {
    var id: Self { self }
    let alias: String
    let bootID: String
    let pid: Int
    let starttime: Int
}

enum WatchStatus: Sendable { case requesting, watching, pending }

struct ProcessWatch: Identifiable, Sendable {
    let id: ProcessKey
    let gpuIndex: Int
    let name: String
    var status: WatchStatus
    fileprivate let requestID = UUID()
}

@MainActor
protocol ProcessNotifying: AnyObject {
    func prepare()
    func authorize() async -> Bool
    func deliver(_ watch: ProcessWatch, completion: @escaping @Sendable (Bool) -> Void)
}

@MainActor
final class ProcessNotifications: NSObject, ProcessNotifying, UNUserNotificationCenterDelegate {
    private lazy var center = UNUserNotificationCenter.current()
    private var requestedAuthorization = false

    func prepare() { center.delegate = self }

    func authorize() async -> Bool {
        let status = await withCheckedContinuation { continuation in
            center.getNotificationSettings { continuation.resume(returning: $0.authorizationStatus) }
        }
        if status == .notDetermined {
            guard !requestedAuthorization else { return false }
            requestedAuthorization = true
            return (try? await center.requestAuthorization(options: [.alert])) == true
        }
        return status == .authorized || status == .provisional
    }

    func deliver(_ watch: ProcessWatch, completion: @escaping @Sendable (Bool) -> Void) {
        let content = UNMutableNotificationContent()
        content.title = "프로세스 종료"
        content.subtitle = watch.name
        content.body = "\(watch.id.alias) · GPU \(watch.gpuIndex)"
        let request = UNNotificationRequest(identifier: watch.requestID.uuidString, content: content, trigger: nil)
        center.add(request) { completion($0 == nil) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                             withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list])
    }
}

/// Shared by both dashboard surfaces. A watch outlives GPU membership and SSH sessions.
@MainActor
final class ProcessWatchService: ObservableObject {
    @Published private var watches: [ProcessKey: ProcessWatch] = [:]
    @Published private(set) var errorMessage: String?
    private let notifications: any ProcessNotifying
    private var permissionRequest: Task<Bool, Never>?
    var canWatch: (ProcessKey, Int, String) -> Bool = { _, _, _ in false }
    var targetsChanged: (String) -> Void = { _ in }

    init(notifications: any ProcessNotifying = ProcessNotifications()) {
        self.notifications = notifications
    }

    func prepareNotifications() { notifications.prepare() }

    var activeCount: Int { watches.values.count { $0.status != .requesting } }

    func status(for key: ProcessKey) -> WatchStatus? { watches[key]?.status }

    func entries(for alias: String) -> [ProcessWatch] {
        watches.values.filter { $0.id.alias == alias }.sorted {
            ($0.id.pid, $0.id.starttime, $0.id.bootID) < ($1.id.pid, $1.id.starttime, $1.id.bootID)
        }
    }

    func toggle(_ key: ProcessKey, gpuIndex: Int, name: String) async {
        if watches[key] != nil { cancel(key); return }
        guard UUID(uuidString: key.bootID) != nil, (1...Int(Int32.max)).contains(key.pid), key.starttime >= 0,
              canWatch(key, gpuIndex, name) else { return }
        guard entries(for: key.alias).count < 128 else {
            errorMessage = "한 장비에서 최대 128개까지 감시할 수 있습니다."
            return
        }

        errorMessage = nil
        let watch = ProcessWatch(id: key, gpuIndex: gpuIndex, name: name, status: .requesting)
        watches[key] = watch
        let granted = await authorize()
        // A user can cancel, remove the host or re-register it while the prompt is visible.
        guard watches[key]?.requestID == watch.requestID else { return }
        guard granted else {
            watches.removeValue(forKey: key)
            errorMessage = "시스템 설정에서 알림을 허용해 주세요."
            return
        }
        watches[key]?.status = canWatch(key, gpuIndex, name) ? .watching : .pending
        targetsChanged(key.alias)
    }

    private func authorize() async -> Bool {
        if let permissionRequest { return await permissionRequest.value }
        let task = Task { [notifications] in await notifications.authorize() }
        permissionRequest = task
        let granted = await task.value
        permissionRequest = nil
        return granted
    }

    func cancel(_ key: ProcessKey) {
        guard let removed = watches.removeValue(forKey: key), removed.status != .requesting else { return }
        targetsChanged(key.alias)
    }

    func forget(_ alias: String) {
        for watch in entries(for: alias) { watches.removeValue(forKey: watch.id) }
    }

    func markPending(_ alias: String) {
        for watch in entries(for: alias) where watch.status == .watching {
            watches[watch.id]?.status = .pending
        }
    }

    func observe(_ snapshot: ServerSnapshot, alias: String) {
        var changed = false
        for watch in entries(for: alias) where watch.status != .requesting {
            let key = watch.id
            let results = snapshot.watchResults?.filter {
                $0.bootID == key.bootID && $0.pid == key.pid && $0.starttime == key.starttime
            }
            let result = snapshot.bootID == key.bootID && results?.count == 1 ? results?.first?.status : nil
            // Never infer an exit from a partial, missing or empty GPU process list.
            if result == "exited" {
                watches.removeValue(forKey: key)
                changed = true
                notifications.deliver(watch) { [weak self] success in
                    guard !success else { return }
                    Task { @MainActor in self?.errorMessage = "종료 알림을 전달하지 못했습니다." }
                }
            } else {
                let status: WatchStatus = result == "alive" ? .watching : .pending
                if status != watch.status { watches[key]?.status = status }
            }
        }
        if changed { targetsChanged(alias) }
    }
}
