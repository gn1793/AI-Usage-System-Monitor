import Foundation
import Security
import LocalAuthentication

enum ProviderKind: String, CaseIterable, Sendable { case codex = "Codex", claude = "Claude Code" }
enum QuotaPeriod: String, Sendable { case fiveHours = "5h", weekly = "Weekly" }
extension ProviderState {
    func window(_ period: QuotaPeriod) -> QuotaWindow? {
        windows.first { $0.name == period.rawValue && (0...100).contains($0.usedPercent) }
    }
}
struct ProviderCredential: Sendable, Equatable { let token: String; let accountID: String? }
protocol CredentialReading: Sendable { func readCodex() async -> ProviderCredential? }
protocol QuotaFetching: Sendable { func fetch(_ provider: ProviderKind) async -> ProviderState }
protocol QuotaTransport: Sendable {
    func get(_ url: URL, credential: ProviderCredential, headers: [String: String]) async throws -> Data
}
enum QuotaError: Error { case http(Int), malformed }

/// Its actor executor performs file and Keychain I/O away from the UI actor.
actor CredentialStore: CredentialReading {
    func readCodex() async -> ProviderCredential? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = (environment["CODEX_HOME"].map { ["\($0)/auth.json"] } ?? []) + ["\(home)/.codex/auth.json", "\(home)/.config/codex/auth.json"]
        for path in paths {
            if let credential = codex(jsonFile(path)) { return credential }
        }
        return codex(keychain("Codex Auth"))
    }
    private func codex(_ json: [String: Any]?) -> ProviderCredential? {
        guard let tokens = json?["tokens"] as? [String: Any], let token = tokens["access_token"] as? String, !token.isEmpty else { return nil }
        return ProviderCredential(token: token, accountID: tokens["account_id"] as? String)
    }
    private func jsonFile(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private func keychain(_ service: String) -> [String: Any]? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne, kSecUseAuthenticationContext as String: context]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

struct HTTPQuotaTransport: QuotaTransport {
    private let session: URLSession
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }
    func get(_ url: URL, credential: ProviderCredential, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw QuotaError.malformed }
        guard (200..<300).contains(http.statusCode) else { throw QuotaError.http(http.statusCode) }
        return data
    }
}

enum QuotaParser {
    static func parse(_ provider: ProviderKind, data: Data) throws -> ProviderState {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw QuotaError.malformed }
        var state = ProviderState(name: provider.rawValue)
        let rows: [(String, QuotaPeriod)] = provider == .codex
            ? [("primary_window", .fiveHours), ("secondary_window", .weekly)]
            : [("five_hour", .fiveHours), ("seven_day", .weekly)]
        let content = json[provider == .codex ? "rate_limit" : "rate_limits"] as? [String: Any] ?? [:]
        for (key, defaultPeriod) in rows {
            guard let row = content[key] as? [String: Any],
                  let number = row[provider == .codex ? "used_percent" : "used_percentage"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
            let percent = number.doubleValue
            guard (0...100).contains(percent) else { continue }
            // A Codex window's duration takes precedence over its primary/secondary slot.
            var period = defaultPeriod
            if provider == .codex, let duration = row["limit_window_seconds"] {
                switch duration as? Double {
                case 18_000: period = .fiveHours
                case 604_800: period = .weekly
                default: continue
                }
            }
            state.windows.append(QuotaWindow(name: period.rawValue, usedPercent: percent, resetAt: reset(provider, row)))
        }
        guard !state.windows.isEmpty else { throw QuotaError.malformed }
        state.status = .connected; state.detail = "Connected"; state.updatedAt = Date(); state.lastAttemptAt = Date()
        return state
    }
    private static func reset(_ provider: ProviderKind, _ row: [String: Any]) -> Date? {
        if provider == .claude {
            guard let value = row["resets_at"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue > 0, value.doubleValue < 253_402_300_800 else { return nil }
            return Date(timeIntervalSince1970: value.doubleValue)
        }
        if let value = row["reset_at"] as? NSNumber { return Date(timeIntervalSince1970: value.doubleValue) }
        if let value = row["reset_after_seconds"] as? NSNumber { return Date().addingTimeInterval(value.doubleValue) }
        return nil
    }
}

actor QuotaClient: QuotaFetching {
    private let credentials: any CredentialReading
    private let transport: any QuotaTransport
    private let claude: ClaudeStatusLine
    init(credentials: any CredentialReading = CredentialStore(), transport: any QuotaTransport = HTTPQuotaTransport(),
         claude: ClaudeStatusLine = ClaudeStatusLine()) {
        self.credentials = credentials; self.transport = transport; self.claude = claude
    }
    func fetch(_ provider: ProviderKind) async -> ProviderState {
        if provider == .claude { return claude.read() }
        var state = ProviderState(name: provider.rawValue)
        state.lastAttemptAt = Date()
        guard let credential = await credentials.readCodex() else {
            state.status = .authenticationRequired; state.detail = "Codex 로그인 후 새로고침하세요."; return state
        }
        do {
            do { return try await requestCodex(credential) }
            catch QuotaError.http(let status) where status == 401 || status == 403 {
                // Only Codex rotates its own credentials.
                if let latest = await credentials.readCodex(), latest != credential {
                    return try await requestCodex(latest)
                }
                throw QuotaError.http(status)
            }
        } catch QuotaError.http(let status) {
            if status == 401 || status == 403 {
                state.status = .authenticationRequired; state.detail = "Codex 인증을 확인하세요 (\(status)). 다시 로그인한 뒤 새로고침하세요."
            } else if status == 429 {
                state.status = .rateLimited; state.detail = "Rate limited. Automatic retry in 5 minutes."
            } else {
                state.status = .unavailable; state.detail = "Usage service returned HTTP \(status). Will retry."
            }
        } catch is CancellationError {
            state.status = .unavailable; state.detail = "Refresh cancelled"
        } catch {
            state.status = .unavailable
            state.detail = error is QuotaError ? "Usage response could not be read. Will retry." : "Network unavailable. Will retry automatically."
        }
        return state
    }
    private func requestCodex(_ credential: ProviderCredential) async throws -> ProviderState {
        let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
        var headers: [String: String] = [:]
        if let id = credential.accountID { headers["ChatGPT-Account-Id"] = id }
        return try QuotaParser.parse(.codex, data: await transport.get(url, credential: credential, headers: headers))
    }
}
