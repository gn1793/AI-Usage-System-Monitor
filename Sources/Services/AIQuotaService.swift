import Foundation
import Combine

@MainActor
final class AIQuotaService: ObservableObject {
    @Published private(set) var providers: [ProviderState] = ProviderKind.allCases.map { ProviderState(name: $0.rawValue) }
    @Published private(set) var openAICredits = OpenAICreditState()
    @Published private(set) var isRefreshingProviders = false
    @Published private(set) var isRefreshingCredits = false
    @Published private(set) var antigravity: AntigravityState?
    @Published private(set) var isRefreshingAntigravity = false
    var isRefreshing: Bool { isRefreshingProviders || isRefreshingCredits || isRefreshingAntigravity }
    var lastQuotaUpdate: Date? {
        let dates = providers.map(\.updatedAt) + [antigravity?.updatedAt]
        return dates.compactMap { $0 }.max()
    }
    let antigravityClient: AntigravityClient?
    private var antigravityTimer: Task<Void, Never>?
    private var antigravityWork: Task<Void, Never>?
    private var lastAntigravityActivity: Date?
    private var lastAntigravityCheck: ContinuousClock.Instant?
    private var dashboardVisible = false
    private let fetcher: any QuotaFetching
    private let creditFetcher: any OpenAICreditFetching
    private let creditCache: (any CreditSnapshotCaching)?
    private let pollingInterval: Duration
    private var creditConfiguration: OpenAICreditConfiguration?
    private var timer: Task<Void, Never>?
    private var providerWork: Task<Void, Never>?
    private var creditWork: Task<Void, Never>?
    private var providerGeneration = UUID()
    private var claudeGeneration = UUID()
    private var creditGeneration = UUID()
    init(fetcher: any QuotaFetching = QuotaClient(), creditFetcher: any OpenAICreditFetching = OpenAICreditClient(),
         creditCache: (any CreditSnapshotCaching)? = UserDefaultsCreditSnapshotCache(), pollingInterval: Duration = .seconds(300),
         antigravityClient: AntigravityClient? = nil) {
        self.fetcher = fetcher; self.creditFetcher = creditFetcher
        self.antigravityClient = antigravityClient
        self.creditCache = creditCache; self.pollingInterval = pollingInterval
    }
    func configureCredits(_ configuration: OpenAICreditConfiguration?, force: Bool = false) {
        guard force || creditConfiguration != configuration else { return }
        creditConfiguration = configuration
        creditGeneration = UUID(); creditWork?.cancel(); creditWork = nil; isRefreshingCredits = false
        if let configuration, let cached = creditCache?.load(), cached.matches(configuration) {
            openAICredits = OpenAICreditState(snapshot: cached.snapshot, status: .waiting,
                detail: configuration.source.refreshesAutomatically ? "Last saved balance. Waiting for the next update." : "Last saved balance. Refresh to check again.", updatedAt: cached.updatedAt)
        } else {
            openAICredits = OpenAICreditState(detail: configuration == nil ? "Connect your billing account to track API credits." : "Waiting for a credit balance.")
            creditCache?.clear()
        }
    }
    func start() {
        guard timer == nil else { return }
        startAntigravity()
        let interval = pollingInterval
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshScheduled()
                do { try await Task.sleep(for: interval) } catch { break }
            }
        }
    }
    private func refreshScheduled() async {
        async let providers: Void = refreshProviders()
        async let credits: Void = refreshCredits(automatic: true)
        _ = await (providers, credits)
    }
    func stop() {
        stopAntigravity()
        providerGeneration = UUID(); claudeGeneration = UUID(); creditGeneration = UUID()
        timer?.cancel(); timer = nil
        providerWork?.cancel(); providerWork = nil; isRefreshingProviders = false
        creditWork?.cancel(); creditWork = nil; isRefreshingCredits = false
    }
    /// Explicit user action from the dashboard's refresh button.
    func refresh() async {
        async let providers: Void = refreshProviders()
        async let credits: Void = refreshCredits()
        async let agy: Void = refreshAntigravity()
        _ = await (providers, credits, agy)
    }

    func setAntigravityEnabled(_ enabled: Bool) {
        stopAntigravity()
        antigravity = enabled && antigravityClient != nil ? AntigravityState() : nil
        if timer != nil { startAntigravity() }
    }

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        guard visible, antigravityTimer != nil else { return }
        Task { [weak self] in await self?.checkAntigravity(opening: true) }
    }

    private func startAntigravity() {
        guard antigravity != nil else { return }
        antigravityTimer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkAntigravity()
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    private func stopAntigravity() {
        antigravityTimer?.cancel()
        antigravityTimer = nil
        antigravityWork?.cancel()
        antigravityWork = nil
        isRefreshingAntigravity = false
        lastAntigravityCheck = nil
    }

    // The CLI takes several seconds to start. Coalesce bursts of activity and
    // skip idle background requests when neither dashboard is visible.
    private func checkAntigravity(opening: Bool = false) async {
        guard antigravityTimer != nil, let client = antigravityClient else { return }
        if let lastAntigravityCheck {
            let elapsed = lastAntigravityCheck.duration(to: .now)
            let active = client.activity != lastAntigravityActivity
            guard active || dashboardVisible else { return }
            let seconds = antigravity?.status == .unavailable ? 60 : (active || opening ? 10 : 30)
            guard elapsed >= .seconds(seconds) else { return }
        }
        await refreshAntigravity()
    }

    private func refreshAntigravity() async {
        guard !Task.isCancelled, antigravity != nil, let client = antigravityClient else { return }
        if let antigravityWork { await antigravityWork.value; return }
        lastAntigravityCheck = .now
        lastAntigravityActivity = client.activity
        isRefreshingAntigravity = true
        let work = Task { [weak self] in
            do {
                let state = try await client.fetch()
                guard !Task.isCancelled else { return }
                self?.antigravity = state
            } catch {
                guard !Task.isCancelled else { return }
                self?.antigravity?.recordFailure("터미널에서 agy usage --json을 확인하세요. 로그인이 필요하면 agy login을 실행한 뒤 새로고침하세요.")
            }
            self?.isRefreshingAntigravity = false
            self?.antigravityWork = nil
        }
        antigravityWork = work
        await work.value
    }
    func refreshProviders() async {
        guard !Task.isCancelled else { return }
        if let providerWork { await providerWork.value; return }
        let fetcher = self.fetcher, generation = providerGeneration
        let work = Task { [weak self] in
            async let codex = fetcher.fetch(.codex)
            await self?.refreshClaude()
            let result = await codex
            guard self?.providerGeneration == generation, !Task.isCancelled else { return }
            self?.publishProvider(result)
        }
        providerWork = work; isRefreshingProviders = true
        await work.value
        guard generation == providerGeneration, !work.isCancelled else { return }
        providerWork = nil; isRefreshingProviders = false
    }
    // A statusLine change should never trigger a network poll or wait for Codex.
    func refreshClaude() async {
        guard !Task.isCancelled else { return }
        let generation = UUID()
        claudeGeneration = generation
        let result = await fetcher.fetch(.claude)
        guard generation == claudeGeneration, !Task.isCancelled else { return }
        publishProvider(result)
    }
    private func publishProvider(_ result: ProviderState) {
        guard let index = providers.firstIndex(where: { $0.name == result.name }) else { return }
        var state = result
        if state.status != .connected && state.windows.isEmpty {
            state.windows = providers[index].windows
            state.updatedAt = providers[index].updatedAt
        }
        providers[index] = state
    }
    func refreshCredits(automatic: Bool = false) async {
        guard !Task.isCancelled, let configuration = creditConfiguration,
              !automatic || configuration.source.refreshesAutomatically else { return }
        if let creditWork { await creditWork.value; return }
        let fetcher = creditFetcher, generation = creditGeneration
        isRefreshingCredits = true
        let work = Task { [weak self] in
            var state = await fetcher.fetch(configuration, now: .now)
            guard let self, generation == creditGeneration, !Task.isCancelled else { return }
            if state.status != .connected, let previous = openAICredits.snapshot {
                state.snapshot = previous
                state.updatedAt = openAICredits.updatedAt
            }
            publishCredits(state)
            isRefreshingCredits = false
            creditWork = nil
        }
        creditWork = work
        await work.value
    }
    /// The connection dialog already verified this balance in a windowless read.
    func acceptBillingConnection(_ configuration: OpenAICreditConfiguration, verified state: OpenAICreditState) {
        guard configuration.source == .webSession, let id = configuration.sessionID,
              state.status == .connected, state.snapshot?.configuration.sessionID == id else { return }
        configureCredits(configuration)
        publishCredits(state)
    }
    private func publishCredits(_ state: OpenAICreditState) {
        if state.status == .connected, let snapshot = state.snapshot, let updatedAt = state.updatedAt {
            creditCache?.save(CachedCreditSnapshot(snapshot: snapshot, updatedAt: updatedAt))
        }
        openAICredits = state
    }
    deinit {
        timer?.cancel(); providerWork?.cancel(); creditWork?.cancel()
        antigravityTimer?.cancel(); antigravityWork?.cancel()
    }
}
