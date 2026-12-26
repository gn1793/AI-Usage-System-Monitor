import Foundation
import Combine

@MainActor
final class AIQuotaService: ObservableObject {
    @Published private(set) var providers: [ProviderState] = ProviderKind.allCases.map { ProviderState(name: $0.rawValue) }
    @Published private(set) var openAICredits = OpenAICreditState()
    @Published private(set) var isRefreshingProviders = false
    @Published private(set) var isRefreshingCredits = false
    var isRefreshing: Bool { isRefreshingProviders || isRefreshingCredits }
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
         creditCache: (any CreditSnapshotCaching)? = UserDefaultsCreditSnapshotCache(), pollingInterval: Duration = .seconds(300)) {
        self.fetcher = fetcher; self.creditFetcher = creditFetcher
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
        providerGeneration = UUID(); claudeGeneration = UUID(); creditGeneration = UUID()
        timer?.cancel(); timer = nil
        providerWork?.cancel(); providerWork = nil; isRefreshingProviders = false
        creditWork?.cancel(); creditWork = nil; isRefreshingCredits = false
    }
    /// Explicit user action from the dashboard's refresh button.
    func refresh() async {
        async let providers: Void = refreshProviders()
        async let credits: Void = refreshCredits()
        _ = await (providers, credits)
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
    deinit { timer?.cancel(); providerWork?.cancel(); creditWork?.cancel() }
}
