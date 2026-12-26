import Foundation

/// The status line may contain private session data. Persist only validated quota fields.
struct ClaudeStatusLine: Sendable {
    static let changed = Notification.Name("dev.local.aiusagesystemmonitor.claudeQuotaChanged")
    let file: URL

    init(file: URL = URL.applicationSupportDirectory
        .appending(path: "AIUsageSystemMonitor/claude-quota.json")) {
        self.file = file
    }

    private struct Snapshot: Codable {
        let updatedAt: Date
        let windows: [QuotaWindow]
    }

    private func load() throws -> Snapshot {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
        guard (1...2).contains(snapshot.windows.count), snapshot.windows.allSatisfy({
            QuotaPeriod(rawValue: $0.name) != nil && (0...100).contains($0.usedPercent)
        }) else { throw QuotaError.malformed }
        return snapshot
    }

    // Claude also reruns statusLine for unrelated UI changes. A repeated or missing
    // reading must not make old data look fresh or erase the last good snapshot.
    @discardableResult
    func record(_ input: Data, now: Date = .now) throws -> Bool {
        guard let state = try? QuotaParser.parse(.claude, data: input) else { return false }
        if let previous = try? load(), previous.windows == state.windows || previous.updatedAt > now {
            return false
        }
        let data = try JSONEncoder().encode(Snapshot(updatedAt: now, windows: state.windows))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        return true
    }

    func read(now: Date = .now) -> ProviderState {
        var state = ProviderState(name: ProviderKind.claude.rawValue, lastAttemptAt: now)
        do {
            let snapshot = try load()
            state.updatedAt = snapshot.updatedAt
            state.windows = snapshot.windows
            let expired = state.windows.contains { ($0.resetAt ?? .distantFuture) <= now }
            if expired || now.timeIntervalSince(snapshot.updatedAt) >= 600 {
                state.detail = "마지막으로 확인한 값입니다. Claude Code에서 새 한도 정보를 기다리고 있습니다."
            } else {
                state.status = .connected
                state.detail = "Claude Code 상태 표시줄에서 받은 사용량입니다."
            }
        } catch CocoaError.fileReadNoSuchFile {
            state.detail = "Claude Code 응답을 기다리고 있습니다. 처음 연결하려면 저장소에서 ./scripts/setup-claude.sh를 실행하세요."
        } catch {
            state.status = .unavailable
            state.detail = "Claude 사용량 파일을 읽을 수 없습니다."
        }
        return state
    }

    /// Runs before NSApplication initialization, with no network or credential access.
    static func capture(passthrough: Bool) {
        umask(0o077)
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if passthrough { FileHandle.standardOutput.write(input) }
        if (try? ClaudeStatusLine().record(input)) == true {
            DistributedNotificationCenter.default().postNotificationName(changed, object: nil,
                                                                          userInfo: nil, deliverImmediately: true)
        }
    }
}
