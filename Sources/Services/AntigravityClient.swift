import Foundation

struct AntigravityState: Sendable {
    var groups: [ProviderState] = []
    var status: ProviderStatus = .waiting
    var detail = "Antigravity 한도를 확인하고 있습니다."
    var updatedAt: Date?
    var isStale: Bool { status != .connected && !groups.isEmpty }

    mutating func recordFailure(_ message: String) {
        status = .unavailable
        detail = message
        for index in groups.indices {
            groups[index].status = status
            groups[index].detail = message
        }
    }
}

enum AntigravityParser {
    // Top-level "usage" counts tokens for the CLI command itself.
    private struct Response: Decodable {
        let status: String
        let command: Command
        struct Command: Decodable {
            let name: String
            let data: Payload
        }
        struct Payload: Decodable { let groups: [Group] }
        struct Group: Decodable {
            let name: String
            let buckets: [Bucket]
        }
        struct Bucket: Decodable {
            let window: String
            let remaining_fraction: Double?
            let reset_time: String?
        }
    }

    static func parse(_ data: Data, now: Date = .now) throws -> AntigravityState {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.status == "SUCCESS", response.command.name == "usage" else { throw QuotaError.malformed }
        var groups = [ProviderState]()
        for group in response.command.data.groups {
            let name: String
            switch group.name {
            case "Gemini Models": name = "Gemini"
            case "Claude and GPT models": name = "Claude & GPT"
            default: name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !name.isEmpty, !groups.contains(where: { $0.name == name }) else { continue }
            var windows = [QuotaWindow]()
            for bucket in group.buckets {
                let period: QuotaPeriod
                switch bucket.window {
                case "5h": period = .fiveHours
                case "weekly": period = .weekly
                default: continue
                }
                guard let fraction = bucket.remaining_fraction, (0...1).contains(fraction),
                      !windows.contains(where: { $0.name == period.rawValue }) else { continue }
                let reset = bucket.reset_time.flatMap { try? Date($0, strategy: .iso8601) }
                windows.append(QuotaWindow(name: period.rawValue, usedPercent: 100 - fraction * 100, resetAt: reset))
            }
            guard !windows.isEmpty else { continue }
            groups.append(ProviderState(name: name, windows: windows, detail: "", updatedAt: now, status: .connected))
        }
        guard !groups.isEmpty else { throw QuotaError.malformed }
        return AntigravityState(groups: groups, status: .connected, detail: "", updatedAt: now)
    }
}

/// Ask the signed-in CLI directly. No prompt, shell, or Google credential access.
struct AntigravityClient: Sendable {
    let executable: URL
    var activityFile = URL.homeDirectory.appending(path: ".gemini/antigravity-cli/conversation_summaries.db")
    var timeout: TimeInterval = 20

    static func installed() -> Self? {
        // A menu bar app launched by Finder doesn't inherit the user's shell PATH.
        let paths = [URL.homeDirectory.appending(path: ".local/bin/agy"),
                     URL(filePath: "/opt/homebrew/bin/agy"), URL(filePath: "/usr/local/bin/agy")]
        guard let url = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return nil }
        return Self(executable: url)
    }

    // Observe only the timestamp, never the contents of a conversation.
    var activity: Date? {
        try? FileManager.default.attributesOfItem(atPath: activityFile.path)[.modificationDate] as? Date
    }

    func fetch() async throws -> AntigravityState {
        let process = Process()
        let work = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let pipe = Pipe()
            process.executableURL = executable
            process.currentDirectoryURL = .homeDirectory
            process.arguments = ["--log-file", "/dev/null", "usage", "--json"]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            try process.run()
            let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            deadline.schedule(deadline: .now() + timeout)
            deadline.setEventHandler { if process.isRunning { process.terminate() } }
            deadline.resume()
            defer { deadline.cancel() }
            if Task.isCancelled && process.isRunning { process.terminate() }
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0, data.count <= 1_048_576 else { throw QuotaError.malformed }
            return try AntigravityParser.parse(data)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
            if process.isRunning { process.terminate() }
        }
    }
}
