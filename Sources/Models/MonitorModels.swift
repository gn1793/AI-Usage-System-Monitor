import Foundation

enum HostKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case desktop, workstation
    var id: String { rawValue }
    var title: String { self == .desktop ? "Desktop" : "Workstation" }
}

struct HostRecord: Codable, Identifiable, Hashable, Sendable {
    var id: String { alias }
    var alias: String
    var enabled: Bool
    var kind: HostKind
    // Used to identify personal MIG allocations. The queue includes every visible user.
    var slurmUser: String?

    static func isValidSlurmUser(_ user: String) -> Bool {
        user.range(of: #"\A[A-Za-z_][A-Za-z0-9_.-]{0,63}\z"#, options: .regularExpression) != nil
    }

    var effectiveSlurmUser: String? {
        guard kind == .workstation, let slurmUser, Self.isValidSlurmUser(slurmUser) else { return nil }
        return slurmUser
    }

    init(alias: String, enabled: Bool = true, kind: HostKind = .desktop, slurmUser: String? = nil) {
        self.alias = alias
        self.enabled = enabled
        self.kind = kind
        if let slurmUser, Self.isValidSlurmUser(slurmUser) { self.slurmUser = slurmUser }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Only a legacy record without the field opts in to Desktop collection.
        let kind = values.contains(.kind) ? try values.decode(HostKind.self, forKey: .kind) : .desktop
        self.init(alias: try values.decode(String.self, forKey: .alias),
                  enabled: try values.decode(Bool.self, forKey: .enabled),
                  kind: kind, slurmUser: try? values.decode(String.self, forKey: .slurmUser))
    }
}

struct HostInfo: Codable, Sendable { var hostname: String; var os: String? }
struct CPUInfo: Codable, Sendable {
    var model: String
    var usagePercent: Double?
    var temperatureC: Double?
    var logicalCoreUsage: [Double?]
    enum CodingKeys: String, CodingKey {
        case model, usagePercent = "usage_percent", temperatureC = "temperature_c", logicalCoreUsage = "logical_core_usage"
    }
}
struct RAMInfo: Codable, Sendable {
    var totalBytes: Int64
    var usedBytes: Int64
    var availableBytes: Int64
    enum CodingKeys: String, CodingKey {
        case totalBytes = "total_bytes", usedBytes = "used_bytes", availableBytes = "available_bytes"
    }
}
struct GPUProcess: Codable, Identifiable, Sendable {
    var id: String { "\(pid):\(starttime)" }
    var pid: Int
    var starttime: Int
    var name: String
    var parentName: String?
    var elapsedSeconds: Int

    enum CodingKeys: String, CodingKey {
        case pid, starttime, name, parentName = "parent_name", elapsedSeconds = "elapsed_seconds"
    }
}

struct ProcessObservation: Codable, Sendable {
    var pid: Int
    var starttime: Int
    var bootID: String
    var status: String

    enum CodingKeys: String, CodingKey {
        case pid, starttime, status, bootID = "boot_id"
    }
}

struct MIGInstance: Codable, Identifiable, Sendable {
    var id: String { uuid }
    var uuid: String
    var index: Int?
    var profile: String?
    var memoryUsedBytes: Int64?
    var memoryFreeBytes: Int64?
    var memoryTotalBytes: Int64?
    var utilizationPercent: Double?
    var temperatureC: Double?
    var assignment: String?
    var utilizationSource: String? = nil

    enum CodingKeys: String, CodingKey {
        case uuid, index, profile, assignment
        case utilizationSource = "utilization_source"
        case memoryUsedBytes = "memory_used_bytes", memoryFreeBytes = "memory_free_bytes", memoryTotalBytes = "memory_total_bytes"
        case utilizationPercent = "utilization_percent", temperatureC = "temperature_c"
    }
}

struct SlurmJob: Codable, Identifiable, Sendable {
    var id: String
    var user: String?
    var name: String
    var state: String
    var elapsed: String
    var reason: String?
}

struct SlurmInfo: Codable, Sendable {
    var status: String
    var updatedAt: Double?
    var jobs: [SlurmJob]?
    var partial: Bool?
    var running: Int?
    var pending: Int?

    enum CodingKeys: String, CodingKey {
        case status, jobs, partial, running, pending, updatedAt = "updated_at"
    }
}

struct GPUInfo: Codable, Identifiable, Sendable {
    var id: String { uuid }
    var index: Int
    var uuid: String
    var name: String
    var memoryUsedBytes: Int64?
    var memoryFreeBytes: Int64?
    var memoryTotalBytes: Int64?
    var utilizationPercent: Double?
    var temperatureC: Double?
    var smUtilizationPercent: Double?
    var processes: [GPUProcess]? = nil
    var processesPartial: Bool? = nil
    var mig: [MIGInstance]? = nil
    var migStatus: String? = nil
    var migWeightedUtilizationPercent: Double? = nil
    enum CodingKeys: String, CodingKey {
        case index, uuid, name
        case memoryUsedBytes = "memory_used_bytes", memoryFreeBytes = "memory_free_bytes", memoryTotalBytes = "memory_total_bytes"
        case utilizationPercent = "utilization_percent", temperatureC = "temperature_c"
        case smUtilizationPercent = "sm_utilization_percent"
        case processes, processesPartial = "processes_partial", mig, migStatus = "mig_status"
        case migWeightedUtilizationPercent = "mig_weighted_utilization_percent"
    }
}
struct ServerSnapshot: Codable, Sendable {
    var protocolVersion: Int
    var type: String
    var sequence: Int
    var timestamp: String
    var host: HostInfo
    var cpu: CPUInfo
    var ram: RAMInfo?
    var gpus: [GPUInfo]
    var gpuBackend: String? = nil
    var gpuError: String? = nil
    var gpuDetectedCount: Int? = nil
    var bootID: String? = nil
    var watchResults: [ProcessObservation]? = nil
    var slurm: SlurmInfo? = nil
    var partial: Bool? = nil
    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version", type, sequence, timestamp, host, cpu, ram, gpus
        case gpuBackend = "gpu_backend", gpuError = "gpu_error", gpuDetectedCount = "gpu_detected_count"
        case bootID = "boot_id", watchResults = "watch_results", slurm, partial
    }
}
struct CollectorMessage: Decodable, Sendable {
    var protocolVersion: Int?
    var type: String
    var message: String?
    var os: String?
    var gpuBackend: String?
    var gpuError: String?
    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version", type, message, os, gpuBackend = "gpu_backend", gpuError = "gpu_error"
    }
}

enum HostConnection: String, Sendable { case disconnected = "Offline", connecting = "Connecting", connected = "Online", failed = "Error", stale = "Stale" }
struct ServerViewState: Identifiable, Sendable {
    let id: String
    var connection: HostConnection = .disconnected
    var snapshot: ServerSnapshot?
    var receivedAt: Date?
    var error: String?
    var gpuBackend: String?
    var gpuError: String?
    var os: String?
    var isStale: Bool { connection != .connected }
}
struct QuotaWindow: Identifiable, Sendable, Codable, Equatable {
    var id: String { name }
    var name: String
    var usedPercent: Double
    var resetAt: Date?
}
enum ProviderStatus: String, Sendable { case waiting, connected, authenticationRequired, rateLimited, unavailable }
struct ProviderState: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var windows: [QuotaWindow] = []
    var detail: String = "Waiting for refresh"
    var updatedAt: Date?
    var status: ProviderStatus = .waiting
    var lastAttemptAt: Date? = nil
    var isStale: Bool { status != .connected && !windows.isEmpty }
}
