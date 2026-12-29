import Foundation
import Combine
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, dark, light
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
}

@MainActor
final class Preferences: ObservableObject {
    static let defaultWidth = 438.0
    static let defaultHeight = 565.0
    static let widthRange = 340.0...1200.0
    static let heightRange = 240.0...1600.0
    private let defaults: UserDefaults
    @Published var showWeekly: Bool { didSet { defaults.set(showWeekly, forKey: "display.weekly") } }
    @Published var showAntigravity: Bool { didSet { defaults.set(showAntigravity, forKey: "display.antigravity") } }
    @Published var showAPI: Bool { didSet { defaults.set(showAPI, forKey: "display.api") } }
    @Published var initialMode: HostKind { didSet { defaults.set(initialMode.rawValue, forKey: "display.initial") } }
    @Published private(set) var autoHeight: Bool
    @Published var hosts: [HostRecord] = [] { didSet { saveHosts() } }
    @Published var popupHeight: Double {
        didSet {
            defaults.set(popupHeight, forKey: "popup.height")
            if autoHeight { autoHeight = false }
        }
    }
    @Published var popupWidth: Double { didSet { defaults.set(popupWidth, forKey: "popup.width") } }
    @Published var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: "appearance.theme") } }
    @Published var energySaving: Bool { didSet { defaults.set(energySaving, forKey: "monitor.energySaving") } }
    @Published var realtime: Bool { didSet { defaults.set(realtime, forKey: "monitor.realtime") } }
    @Published var openAICredits: OpenAICreditConfiguration? {
        didSet {
            if let openAICredits, let data = try? JSONEncoder().encode(openAICredits) {
                defaults.set(data, forKey: "openai.credits.v1")
            } else { defaults.set(Data("null".utf8), forKey: "openai.credits.v1") }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func size(_ key: String, fallback: Double, range: ClosedRange<Double>) -> Double {
            let value = defaults.double(forKey: key)
            return value.isFinite && range.contains(value) ? value : fallback
        }
        showWeekly = defaults.object(forKey: "display.weekly") as? Bool ?? true
        showAntigravity = defaults.object(forKey: "display.antigravity") as? Bool ?? true
        showAPI = defaults.object(forKey: "display.api") as? Bool ?? true
        initialMode = HostKind(rawValue: defaults.string(forKey: "display.initial") ?? "") ?? .desktop
        popupHeight = size("popup.height", fallback: Self.defaultHeight, range: Self.heightRange)
        popupWidth = size("popup.width", fallback: Self.defaultWidth, range: Self.widthRange)
        autoHeight = !Self.heightRange.contains(defaults.double(forKey: "popup.height"))
        theme = AppTheme(rawValue: defaults.string(forKey: "appearance.theme") ?? "system") ?? .system
        energySaving = defaults.bool(forKey: "monitor.energySaving")
        realtime = defaults.bool(forKey: "monitor.realtime")
        if let data = defaults.data(forKey: "openai.credits.v1") {
            openAICredits = try? JSONDecoder().decode(OpenAICreditConfiguration.self, from: data)
        } else if UserDefaultsCreditSnapshotCache(defaults: defaults).load()?.snapshot.configuration.source == .brave {
            // Previous releases could save a Brave balance using the implicit default source.
            openAICredits = .braveSession
        }
        if let data = defaults.data(forKey: "hosts.v1"), let decoded = try? JSONDecoder().decode([SavedHost].self, from: data) {
            var seen = Set<String>()
            let valid = decoded.compactMap(\.record).filter { Self.validationError($0.alias) == nil && seen.insert($0.alias).inserted }
            // Bypass didSet during migration. Save only on an explicit edit.
            _hosts = Published(initialValue: valid)
        }
    }
    // A malformed element must not invalidate its neighbors in hosts.v1.
    private struct SavedHost: Decodable {
        let record: HostRecord?
        init(from decoder: Decoder) { record = try? HostRecord(from: decoder) }
    }
    static func validationError(_ alias: String) -> String? {
        guard !alias.isEmpty else { return "Enter an SSH host alias." }
        guard alias.count <= 253 else { return "The host alias is too long (maximum 253 characters)." }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@:%[]"))
        guard !alias.hasPrefix("-"), alias.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return "Use a host alias or user@host, without spaces, shell characters or leading '-'."
        }
        return nil
    }
    @discardableResult func add(_ name: String, kind: HostKind = .desktop) -> String? {
        let alias = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = Self.validationError(alias) { return error }
        guard !hosts.contains(where: { $0.alias == alias }) else { return "This host is already in the list." }
        hosts.append(HostRecord(alias: alias, kind: kind)); return nil
    }
    func savePanelSize(_ size: CGSize) {
        let width = min(Self.widthRange.upperBound, max(Self.widthRange.lowerBound, size.width.rounded()))
        let height = min(Self.heightRange.upperBound, max(Self.heightRange.lowerBound, size.height.rounded()))
        if popupWidth != width { popupWidth = width }
        if popupHeight != height || autoHeight { popupHeight = height }
    }
    func resetPanelSize() {
        popupWidth = Self.defaultWidth
        popupHeight = Self.defaultHeight
        defaults.removeObject(forKey: "popup.height")
        autoHeight = true
    }
    private func saveHosts() {
        if let data = try? JSONEncoder().encode(hosts) { defaults.set(data, forKey: "hosts.v1") }
    }
}
