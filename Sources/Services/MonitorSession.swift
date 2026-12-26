import Foundation

protocol MonitoringSession: AnyObject, Sendable {
    func start() throws
    func send(_ command: [String: Any])
    func stop()
}

extension MonitoringSession {
    func configure(kind: HostKind, watches: [ProcessWatch], slurmUser: String? = nil) {
        let targets: [[String: Any]] = watches.compactMap { watch in
            guard kind == .desktop, watch.status != .requesting else { return nil }
            return ["boot_id": watch.id.bootID, "pid": watch.id.pid, "starttime": watch.id.starttime]
        }
        var command: [String: Any] = ["command": "configure", "kind": kind.rawValue, "watches": targets]
        if kind == .workstation, let slurmUser, HostRecord.isValidSlurmUser(slurmUser) {
            command["slurm_user"] = slurmUser
        }
        send(command)
    }
}

enum CollectorEvent: Sendable {
    case snapshot(ServerSnapshot)
    case hello(CollectorMessage)
    case error(String)
}
