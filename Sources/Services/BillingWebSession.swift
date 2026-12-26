import AppKit
import WebKit

/// Owns the authenticated billing profile. Only connect() presents UI.
@MainActor
final class BillingWebSession {
    static let shared = BillingWebSession()
    private let defaults = UserDefaults.standard
    private let activeKey = "openai.billing.activeProfile"
    private let profilesKey = "openai.billing.ownedProfiles"
    private let pendingKey = "openai.billing.pendingProfile"
    private var setup: BillingConnectionWindow?
    private var deleting = Set<UUID>()

    private struct Profile: Codable {
        let id: UUID
        let organization: BillingOrganization?
    }
    private var activeProfile: Profile? {
        guard let data = defaults.data(forKey: activeKey) else { return nil }
        return try? JSONDecoder().decode(Profile.self, from: data)
    }
    private var activeID: UUID? { activeProfile?.id }
    private var ownedProfiles: [UUID] {
        get { (defaults.stringArray(forKey: profilesKey) ?? []).compactMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue.map(\.uuidString), forKey: profilesKey) }
    }
    private var pendingID: UUID? {
        get { defaults.string(forKey: pendingKey).flatMap(UUID.init(uuidString:)) }
        // An empty value distinguishes a cancelled attempt from a pre-migration installation.
        set { defaults.set(newValue?.uuidString ?? "", forKey: pendingKey) }
    }

    private static func resumableProfile(owned: [UUID], active: UUID?, saved: String?) -> UUID? {
        // Older versions appended one isolated store per sign-in attempt.
        guard let saved else { return active == nil ? owned.last : nil }
        guard let id = UUID(uuidString: saved), id != active, owned.contains(id) else { return nil }
        return id
    }

    private init() {
        pendingID = Self.resumableProfile(owned: ownedProfiles, active: activeID, saved: defaults.string(forKey: pendingKey))
        let abandoned = ownedProfiles.filter { $0 != activeID && $0 != pendingID }
        if !abandoned.isEmpty { Task { for id in abandoned { await discard(id) } } }
    }

    func read(connectionID: UUID) async throws -> Data {
        guard let profile = activeProfile, profile.id == connectionID else { return BillingPage.failure("login_required") }
        let data = try await BillingPage.readProfile(connectionID, organization: profile.organization)
        try Task.checkCancellation()
        guard activeID == connectionID else { return BillingPage.failure("login_required") }
        return data
    }

    func connect(completion: @escaping (UUID, OpenAICreditState) -> Void) {
        if let setup { setup.present(); return }
        let id = pendingID ?? UUID()
        if pendingID == nil {
            ownedProfiles.append(id)
            pendingID = id
        }
        let controller = BillingConnectionWindow(id: id)
        controller.onAccepted = { [weak self] organization, state in
            guard let self, self.setup?.id == id else { return }
            let previous = self.activeID
            guard let profile = try? JSONEncoder().encode(Profile(id: id, organization: organization)) else { return }
            self.defaults.set(profile, forKey: self.activeKey)
            self.pendingID = nil
            self.setup?.close()
            completion(id, state)
            if let previous { Task { await self.discard(previous) } }
        }
        controller.onClosed = { [weak self] in
            guard let self, self.setup?.id == id else { return }
            self.setup = nil
            if self.pendingID == id { self.pendingID = nil }
            if id != self.activeID { Task { await self.discard(id) } }
        }
        setup = controller
        controller.present()
    }

    func disconnect() async {
        let ids = ownedProfiles
        defaults.removeObject(forKey: activeKey)
        pendingID = nil
        setup?.close()
        for id in ids { await discard(id) }
    }

    private func discard(_ id: UUID) async {
        guard id != activeID, id != pendingID, id != setup?.id, deleting.insert(id).inserted else { return }
        defer { deleting.remove(id) }
        let store = WKWebsiteDataStore(forIdentifier: id)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        // WebKit can still be releasing an in-flight web view. Retry at the next launch.
        do {
            try await WKWebsiteDataStore.remove(forIdentifier: id)
            ownedProfiles.removeAll { $0 == id }
        } catch { }
    }
}

/// Preserve only an explicit organization selector from the billing URL.
private struct BillingOrganization: Codable, Equatable {
    let name: String
    let id: String

    init?(from url: URL?) throws {
        let names = ["organization", "org", "organization_id", "org_id", "organizationId"]
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let organizations = items.filter { names.contains($0.name) }
        guard let item = organizations.first else { return nil }
        guard let value = item.value, value.count <= 256, value.range(of: #"^org-[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              organizations.allSatisfy({ $0.value == value }) else { throw URLError(.badURL) }
        name = item.name
        id = value
    }
}

@MainActor
private enum BillingPage {
    static let url = URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!

    static func isGrantPage(_ candidate: URL?) -> Bool {
        guard let candidate, candidate.scheme == "https", candidate.host == url.host,
              candidate.user == nil, candidate.password == nil, candidate.port == nil || candidate.port == 443
        else { return false }
        return candidate.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            == url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func makeView(_ id: UUID) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
        configuration.preferences.inactiveSchedulingPolicy = .none
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 650), configuration: configuration)
    }

    static func failure(_ code: String) -> Data {
        (try? JSONEncoder().encode(["error": code])) ?? Data()
    }

    static func readProfile(_ id: UUID, organization: BillingOrganization?) async throws -> Data {
        let view = makeView(id)
        let navigation = BackgroundBillingNavigation()
        view.navigationDelegate = navigation
        defer { view.stopLoading(); view.navigationDelegate = nil }
        let target = organization.map { url.appending(queryItems: [URLQueryItem(name: $0.name, value: $0.id)]) } ?? url
        view.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        return try await extract(in: view, navigation: navigation, organization: organization)
    }

    /// The page is a client-rendered table. Wait for navigation and two equal
    /// snapshots, including when a provisional empty state precedes real rows.
    static func extract(in view: WKWebView, navigation: BackgroundBillingNavigation? = nil, organization: BillingOrganization?) async throws -> Data {
        guard let scriptURL = Bundle.main.url(forResource: "ExtractCreditGrants", withExtension: "js") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let expression = try String(contentsOf: scriptURL, encoding: .utf8)
        let script = "JSON.stringify(" + expression + ")"
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var previous: Data?
        var sample: Data?
        var evaluating = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let error = navigation?.failure { return failure(error) }
            if !view.isLoading, let currentURL = view.url {
                guard isGrantPage(currentURL) else { return failure("login_required") }
                if let organization, (try? BillingOrganization(from: currentURL))?.id != organization.id {
                    return failure("organization_changed")
                }
                if let payload = sample {
                    sample = nil
                    let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
                    if let error = object?["error"] as? String {
                        if error != "table_not_ready" { return payload }
                        previous = nil
                    } else if object?["currency"] as? String == "USD", object?["rows"] is [[String]] {
                        if previous == payload { return payload }
                        previous = payload
                    } else { return failure("table_unrecognized") }
                }
                if !evaluating {
                    evaluating = true
                    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                        evaluating = false
                        switch result {
                        case .success(let value):
                            if let json = value as? String, json.utf8.count <= 1_048_576 {
                                sample = Data(json.utf8)
                            } else { sample = failure("table_unrecognized") }
                        case .failure:
                            // Navigation can briefly invalidate a JS context.
                            previous = nil
                        }
                    }
                }
            } else {
                previous = nil
                sample = nil
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        return failure("table_not_ready")
    }
}

/// A background page cannot launch apps or present authentication prompts.
@MainActor
private final class BackgroundBillingNavigation: NSObject, WKNavigationDelegate {
    var failure: String?
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame, action.request.url?.scheme == "https", !action.shouldPerformDownload else { return .cancel }
        if frame.isMainFrame && !BillingPage.isGrantPage(action.request.url) {
            failure = "login_required"
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse else { return .allow }
        switch http.statusCode {
        case 401, 403: failure = "login_required"
        case 400...599: failure = "network_error"
        default: return .allow
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if failure == nil { failure = "network_error" }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if failure == nil { failure = "network_error" }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failure = "network_error" }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

@MainActor
private final class BillingConnectionWindow: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    let id: UUID
    var onAccepted: ((BillingOrganization?, OpenAICreditState) -> Void)?
    var onClosed: (() -> Void)?
    private let webView: WKWebView
    private let hint = NSTextField(wrappingLabelWithString: "Sign in and select your organization. If your sign-in provider requires an external browser, use Brave or Costs API in Settings.")
    private let useButton = NSButton(title: "Use organization", target: nil, action: nil)
    private var check: Task<Void, Never>?

    init(id: UUID) {
        self.id = id
        webView = BillingPage.makeView(id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Connect OpenAI Billing"
        window.contentMinSize = NSSize(width: 480, height: 360)
        window.isReleasedWhenClosed = false
        window.delegate = self
        webView.navigationDelegate = self
        useButton.target = self
        useButton.action = #selector(confirm)
        let grants = NSButton(title: "Credit Grants", target: self, action: #selector(openGrants))
        let actions = NSStackView(views: [hint, grants, useButton])
        actions.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let content = NSStackView(views: [actions, webView])
        content.orientation = .vertical
        content.spacing = 0
        window.contentView = content
        NSLayoutConstraint.activate([webView.widthAnchor.constraint(equalTo: content.widthAnchor),
                                     actions.widthAnchor.constraint(equalTo: content.widthAnchor)])
        window.center()
        openGrants()
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func openGrants() { webView.load(URLRequest(url: BillingPage.url)) }

    @objc private func confirm() {
        guard check == nil, BillingPage.isGrantPage(webView.url), !webView.isLoading else {
            hint.stringValue = "Open Credit Grants and wait for your balance to appear."
            return
        }
        useButton.isEnabled = false
        hint.stringValue = "Checking the selected organization in the background…"
        check = Task {
            defer { useButton.isEnabled = true; check = nil }
            do {
                let organization = try BillingOrganization(from: webView.url)
                let displayed = try await BillingPage.extract(in: webView, organization: organization)
                let displayedState = try BraveGrantParser.parse(displayed, now: .now, source: .webSession)
                guard displayedState.status == .connected else {
                    hint.stringValue = displayedState.detail
                    return
                }
                let hidden = try await BillingPage.readProfile(id, organization: organization)
                try Task.checkCancellation()
                var confirmed = try BraveGrantParser.parse(hidden, now: .now, source: .webSession)
                guard confirmed.status == .connected else {
                    hint.stringValue = confirmed.detail
                    return
                }
                guard BillingPage.isGrantPage(webView.url), try BillingOrganization(from: webView.url) == organization,
                      organization != nil || hidden == displayed else {
                    hint.stringValue = "The background session could not confirm this balance. Check Credit Grants and try again."
                    return
                }
                confirmed.snapshot?.configuration.sessionID = id
                onAccepted?(organization, confirmed)
            } catch is CancellationError {
                return
            } catch let error as BraveGrantError {
                hint.stringValue = error.localizedDescription
            } catch let error as URLError where error.code == .badURL {
                hint.stringValue = "The billing link has an unrecognized organization. Open Credit Grants and select the organization again."
            } catch {
                hint.stringValue = "Could not load the Credit Grants reader. Reopen the app and try again."
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        check?.cancel()
        webView.stopLoading()
        onClosed?()
        onAccepted = nil
        onClosed = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        window?.title = "Connect OpenAI Billing · " + (webView.url?.host ?? "")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.request.url?.scheme == "https", !action.shouldPerformDownload else { return .cancel }
        if action.targetFrame == nil {
            if action.navigationType == .linkActivated { webView.load(action.request) }
            return .cancel
        }
        return .allow
    }
}
