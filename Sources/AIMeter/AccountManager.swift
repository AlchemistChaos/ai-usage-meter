import Foundation
import SwiftUI

@MainActor
final class AccountManager: ObservableObject {
    /// One instance shared by the menu-bar dashboard.
    static let shared = AccountManager()
    @Published private(set) var accounts: [Account] = []
    @Published private(set) var lastRefresh: Date?
    @Published var lastError: String?

    private var timer: Timer?
    /// Codex usage is a live app-server request — poll at most once a minute.
    private var lastCodexPoll: Date?
    private var lastCodexPollAccountID: String?
    private var lastCodexLiveSnapshotAccountID: String?
    private var lastCodexLiveSnapshotCapturedAt: Date?
    private var codexPollInFlightAccountID: String?
    private var codexProfilePollInFlight = Set<String>()
    private var lastCodexProfilePoll: [String: Date] = [:]
    private var codexProfileErrorsByAccountID: [String: String] = [:]
    private var codexUsageError: String?
    /// Claude usage is a real network call — poll at most once a minute.
    private var lastClaudePoll: Date?
    private var claudePollInFlight = false
    private var claudeUsageError: String?
    private var claudeProfileErrorsByUUID: [String: String] = [:]
    private var claudeOAuthReconnectUUIDs = Set<String>()
    /// Antigravity (`agy`) usage is a local zero-token CLI command — poll at most once a minute.
    private var lastGeminiPoll: Date?
    private var lastGeminiLiveCapturedAt: Date?
    private var geminiPollInFlight = false
    private var geminiUsageError: String?
    /// Email of the card whose Reconnect started the pending sign-in, and the
    /// notice shown until the next sign-in when a different account signed in.
    private var reconnectTargetEmail: [ProviderKind: String] = [:]
    private var reconnectNotice: String?
    init(startPolling: Bool = true) {
        try? ProfileStore.ensureDirs()
        try? ClaudeProfileStore.migrateLegacyProfiles()
        if startPolling {
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
    }

    func refresh() {
        rebuildAccounts()
        lastRefresh = Date()
        pollCodexUsageIfStale()
        pollSavedCodexProfilesIfStale()
        pollClaudeUsageIfStale()
        pollGeminiUsageIfStale()
    }

    /// Swap real emails for distinct placeholders when demo mode is on.
    private static func applyDemoLabels(_ accounts: [Account]) -> [Account] {
        guard Account.demoMode else { return accounts }
        return accounts.enumerated().map { i, a in
            a.relabelled(Account.demoLabels[i % Account.demoLabels.count])
        }
    }

    private func rebuildAccounts() {
        var result = codexAccounts()
        result.append(contentsOf: claudeAccounts())
        result.append(contentsOf: geminiAccounts())
        accounts = Self.applyDemoLabels(result)
    }

    // MARK: - Codex (local: JWT + sqlite log harvest)

    private func codexAccounts() -> [Account] {
        var result: [Account] = []

        let liveCredential = ProfileStore.activeCredentialPath(.codex)
        let liveIdentity = CodexProvider.identity(at: liveCredential)

        // SQLite rows have no account ID. Only use one when it was recorded
        // after this credential file became active, or an account switch could
        // make the menu-bar C value show the previous account's reading.
        let credentialModifiedAt = CodexProvider.modificationDate(at: liveCredential)
        if let snapshot = CodexProvider.latestSnapshot(),
           let live = liveIdentity,
           let credentialModifiedAt,
           CodexProvider.canAttributeSQLiteFallback(
               capturedAt: snapshot.capturedAt,
               credentialModifiedAt: credentialModifiedAt) {
            SnapshotCache.put(accountID: live.accountID, snapshot: snapshot)
        }

        let desktopIsRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: CodexProvider.desktopBundleIdentifier).isEmpty
        let desktopState = CodexProvider.desktopAccountState()
        let activeAccountID = CodexProvider.activeAccountIdentity(
            desktopAccountID: desktopState?.accountID,
            desktopModifiedAt: desktopState?.modifiedAt,
            desktopIsRunning: desktopIsRunning,
            cliAccountID: liveIdentity?.accountID,
            cliCredentialModifiedAt: credentialModifiedAt)
        let profileNames = ProfileStore.listProfiles(.codex)
        let activeProfileName = profileNames.first { name in
            CodexProvider.accountIdentity(
                at: ProfileStore.profileFile(.codex, name)) == activeAccountID
        }

        // Someone may be logged in without having imported that account yet.
        if activeProfileName == nil, let activeAccountID {
            let cached = SnapshotCache.get(accountID: activeAccountID)
            let activeIsCLI = liveIdentity?.accountID == activeAccountID
            let status: DataStatus = cached.map {
                codexDataStatus(
                    cachedAt: $0.capturedAt,
                    accountID: activeAccountID,
                    activeAccountID: activeAccountID)
            } ?? .noData(reason: "use Codex once to record limits")
            result.append(Account(
                provider: .codex,
                profileName: activeIsCLI
                    ? (liveIdentity?.email ?? "current")
                    : "Codex desktop",
                email: activeIsCLI ? liveIdentity?.email : nil,
                plan: cached?.plan ?? (activeIsCLI ? liveIdentity?.plan : nil),
                isActive: true,
                windows: cached?.projectedWindows() ?? [],
                status: status))
        }

        for name in profileNames {
            let url = ProfileStore.profileFile(.codex, name)
            guard let id = CodexProvider.identity(at: url) else {
                result.append(Account(
                    provider: .codex, profileName: name, email: nil, plan: nil,
                    isActive: false, windows: [],
                    status: .error("unreadable credential")))
                continue
            }
            let cached = SnapshotCache.get(accountID: id.accountID)
            let status: DataStatus
            if let error = CodexProvider.savedProfileError(
                accountID: id.accountID,
                activeAccountID: activeAccountID,
                errors: codexProfileErrorsByAccountID) {
                status = .reconnectRequired(error, cachedAt: cached?.capturedAt)
            } else {
                status = cached.map {
                    codexDataStatus(
                        cachedAt: $0.capturedAt,
                        accountID: id.accountID,
                        activeAccountID: activeAccountID)
                } ?? .noData(reason: "waiting for first live reading")
            }
            result.append(Account(
                provider: .codex,
                profileName: name,
                email: id.email,
                plan: cached?.plan ?? id.plan,
                isActive: id.accountID == activeAccountID,
                windows: cached?.projectedWindows() ?? [],
                status: status))
        }
        return result
    }

    private func codexDataStatus(
        cachedAt: Date,
        accountID: String,
        activeAccountID: String?
    ) -> DataStatus {
        if accountID == activeAccountID,
           lastCodexLiveSnapshotAccountID == accountID,
           lastCodexLiveSnapshotCapturedAt == cachedAt {
            return .live(cachedAt)
        }
        return .cached(cachedAt)
    }

    /// Fetch the active Codex account directly through the installed official
    /// client. A changed account bypasses the normal one-minute throttle.
    private func pollCodexUsageIfStale() {
        guard let identity = CodexProvider.identity(
            at: ProfileStore.activeCredentialPath(.codex))
        else { return }
        let requestedAccountID = identity.accountID
        let isFreshForAccount = lastCodexPollAccountID == requestedAccountID
            && (lastCodexPoll.map { -$0.timeIntervalSinceNow <= 60 } ?? false)
        guard codexPollInFlightAccountID == nil, !isFreshForAccount else { return }

        codexPollInFlightAccountID = requestedAccountID
        Task { @MainActor in
            defer {
                if codexPollInFlightAccountID == requestedAccountID {
                    codexPollInFlightAccountID = nil
                }
                // A switch can occur while the old account's helper is still
                // running. Re-evaluate immediately so the new account does not
                // wait for the next one-minute refresh timer.
                pollCodexUsageIfStale()
            }
            do {
                let snapshot = try await CodexRateLimitClient.fetchSnapshot()
                lastCodexPoll = Date()
                lastCodexPollAccountID = requestedAccountID

                // The helper authenticated at launch. Never attribute its
                // response to an account switched in while it was running.
                guard CodexProvider.identity(
                    at: ProfileStore.activeCredentialPath(.codex))?.accountID
                        == requestedAccountID
                else { return }

                SnapshotCache.put(
                    accountID: requestedAccountID,
                    snapshot: snapshot)
                if let cached = SnapshotCache.get(accountID: requestedAccountID) {
                    lastCodexLiveSnapshotAccountID = requestedAccountID
                    lastCodexLiveSnapshotCapturedAt = cached.capturedAt
                }
                codexUsageError = nil
                codexProfileErrorsByAccountID[requestedAccountID] = nil
                publishUsageErrors()

                rebuildAccounts()
            } catch {
                lastCodexPoll = Date()
                lastCodexPollAccountID = requestedAccountID
                codexUsageError = "Codex: \(error.localizedDescription)"
                publishUsageErrors()
            }
        }
    }

    /// Poll saved accounts through isolated Codex homes so every account can
    /// stay fresh without replacing the credential active in Codex CLI.
    private func pollSavedCodexProfilesIfStale() {
        let activeAccountID = CodexProvider.identity(
            at: ProfileStore.activeCredentialPath(.codex))?.accountID
        for name in ProfileStore.listProfiles(.codex) {
            let credential = ProfileStore.profileFile(.codex, name)
            guard let identity = CodexProvider.identity(at: credential),
                  identity.accountID != activeAccountID
            else { continue }
            let accountID = identity.accountID
            let fresh = lastCodexProfilePoll[accountID].map {
                -$0.timeIntervalSinceNow <= 60
            } ?? false
            guard !fresh, !codexProfilePollInFlight.contains(accountID) else { continue }

            codexProfilePollInFlight.insert(accountID)
            let home = credential.deletingLastPathComponent()
            Task { @MainActor in
                defer {
                    codexProfilePollInFlight.remove(accountID)
                    lastCodexProfilePoll[accountID] = Date()
                }
                do {
                    let snapshot = try await CodexRateLimitClient.fetchSnapshot(
                        codexHome: home)
                    guard CodexProvider.identity(at: credential)?.accountID == accountID
                    else { return }
                    SnapshotCache.put(accountID: accountID, snapshot: snapshot)
                    codexProfileErrorsByAccountID[accountID] = nil
                    rebuildAccounts()
                } catch {
                    // Only an auth failure means the login expired; otherwise
                    // keep the cached reading, which shows its own age.
                    let failure = CodexRateLimitClient.savedProfileFailure(error)
                    codexProfileErrorsByAccountID[accountID] =
                        failure.needsReconnect ? failure.message : nil
                    rebuildAccounts()
                }
            }
        }
    }

    // MARK: - Claude (app-stored OAuth tokens + live usage endpoint)

    private func claudeAccounts() -> [Account] {
        guard let identity = ClaudeProvider.identity() else {
            return [Account(
                provider: .claude, profileName: "not-detected",
                email: nil, plan: nil, isActive: false, windows: [],
                status: .noData(reason: "no Claude login found in ~/.claude.json"))]
        }

        var result: [Account] = []
        let profiles = ClaudeProvider.listProfiles()
        let activeProfile = profiles.first {
            ClaudeProvider.storedProfile($0).accountUuid == identity.accountUuid
        }

        // Current login, shown even before it's been imported as a profile.
        if activeProfile == nil {
            result.append(claudeAccount(
                name: identity.email ?? "current",
                uuid: identity.accountUuid,
                email: identity.email, plan: identity.plan, isActive: true))
        }

        for name in profiles {
            let stored = ClaudeProvider.storedProfile(name)
            let isActive = name == activeProfile
            result.append(claudeAccount(
                name: name,
                uuid: stored.accountUuid,
                email: isActive ? identity.email : stored.email,
                plan: isActive ? identity.plan : stored.plan,
                isActive: isActive))
        }
        return result
    }

    private func claudeAccount(
        name: String, uuid: String?, email: String?, plan: String?, isActive: Bool
    ) -> Account {
        let cached = uuid.flatMap { SnapshotCache.get(accountID: "claude:\($0)") }
        if let uuid, let error = claudeProfileErrorsByUUID[uuid] {
            return Account(
                provider: .claude,
                profileName: name,
                email: email,
                plan: plan,
                isActive: isActive,
                windows: cached?.projectedWindows(dropsExpiredWindows: true) ?? [],
                status: .reconnectRequired(error, cachedAt: cached?.capturedAt))
        }
        return Account(
            provider: .claude,
            profileName: name,
            email: email,
            plan: plan,
            isActive: isActive,
            windows: cached?.projectedWindows(dropsExpiredWindows: true) ?? [],
            status: cached.map { isActive ? .live($0.capturedAt) : .cached($0.capturedAt) }
                ?? .noData(reason: isActive
                    ? "sign in via “Add Claude account…” below to see limits"
                    : "no reading yet"),
            oauthNeedsReconnect: uuid.map { claudeOAuthReconnectUUIDs.contains($0) } ?? false)
    }

    /// Fetch usage for EVERY Claude account. The per-account statusline
    /// readings written by the Claude Code hook need no login, so they are the
    /// durable source; the live endpoint only adds fresher and model-scoped
    /// windows when a usable token exists. A dead AI Meter login therefore
    /// only matters for an account Claude Code has never reported.
    private func pollClaudeUsageIfStale() {
        guard !claudePollInFlight,
              lastClaudePoll.map({ -$0.timeIntervalSinceNow >= 60 }) ?? true
        else { return }

        let profiles = ClaudeProvider.listProfiles()
        // The active Claude Code account comes from Claude Code itself (identity +
        // statusline + keychain), not from a saved profile — so having zero saved
        // profiles must not skip the poll, or a fresh install never shows Claude.
        guard !profiles.isEmpty || ClaudeProvider.identity() != nil else { return }

        claudePollInFlight = true
        Task { @MainActor in
            defer { claudePollInFlight = false }
            let readings = ClaudeProvider.statuslineSnapshotsByAccount()
            var polled = Set<String>()
            var failures: [String] = []

            if let active = ClaudeProvider.identity() {
                let activeUUID = active.accountUuid
                let activeProfileName = profiles.first {
                    ClaudeProvider.storedProfile($0).accountUuid == activeUUID
                }
                // Only the account's own AI Meter login: a token borrowed from
                // Claude Code carries no account and was once another's.
                let endpoint: Result<[UsageWindow], Error> = if let activeProfileName {
                    await Self.claudeUsage {
                        try await ClaudeProvider.usableToken(for: activeProfileName)
                    }
                } else {
                    .failure(URLError(.userAuthenticationRequired))
                }
                recordClaudeUsage(
                    uuid: activeUUID,
                    label: active.email ?? "Claude Code",
                    reading: readings[activeUUID],
                    endpoint: endpoint,
                    failures: &failures)
                polled.insert(activeUUID)
            }

            for name in profiles {
                // Skip profiles that are the same account we already polled.
                let stored = ClaudeProvider.storedProfile(name)
                let profileUUID = stored.accountUuid
                    ?? ClaudeProvider.profileToken(name)?.accountUuid
                if let profileUUID, polled.contains(profileUUID) { continue }
                let endpoint = await Self.claudeUsage {
                    try await ClaudeProvider.usableToken(for: name)
                }
                guard let profileUUID else {
                    if case .failure(let error) = endpoint {
                        failures.append("\(name): \(error.localizedDescription)")
                    }
                    continue
                }
                recordClaudeUsage(
                    uuid: profileUUID,
                    label: stored.email ?? name,
                    reading: readings[profileUUID],
                    endpoint: endpoint,
                    failures: &failures)
                polled.insert(profileUUID)
            }

            lastClaudePoll = Date()
            claudeUsageError = failures.isEmpty
                ? nil
                : "Claude: \(failures.joined(separator: " · "))"
            publishUsageErrors()
            rebuildAccounts()
        }
    }

    private static func claudeUsage(
        token: () async throws -> ClaudeProvider.ProfileToken
    ) async -> Result<[UsageWindow], Error> {
        do {
            let accessToken = try await token().accessToken
            return .success(try await ClaudeProvider.fetchUsage(token: accessToken))
        } catch {
            return .failure(error)
        }
    }

    /// Cache one account's reading and drive its card's reconnect state off
    /// claudeProfileErrorsByUUID[uuid], so stale windows are never shown live.
    private func recordClaudeUsage(
        uuid: String,
        label: String,
        reading: CodexProvider.Snapshot?,
        endpoint: Result<[UsageWindow], Error>,
        failures: inout [String]
    ) {
        let outcome = ClaudeProvider.accountUsage(
            statusline: reading,
            endpoint: endpoint,
            cached: SnapshotCache.get(accountID: "claude:\(uuid)"))
        if let snapshot = outcome.snapshot {
            SnapshotCache.put(accountID: "claude:\(uuid)", snapshot: snapshot)
        }
        claudeProfileErrorsByUUID[uuid] = outcome.needsReconnect
            ? ClaudeProvider.reconnectAccountMessage
            : nil
        if outcome.oauthNeedsReconnect && !outcome.needsReconnect {
            claudeOAuthReconnectUUIDs.insert(uuid)
        } else {
            claudeOAuthReconnectUUIDs.remove(uuid)
        }
        // A dead login is shown on the account's own card; the banner keeps
        // only failures that have no card-level signal.
        if let failure = outcome.failure, !outcome.needsReconnect {
            failures.append("\(label): \(failure)")
        }
    }

    // MARK: - Gemini / Antigravity (`agy -p /usage`)

    private func geminiAccounts() -> [Account] {
        let cached = SnapshotCache.get(accountID: AntigravityProvider.accountCacheKey)
        guard AntigravityProvider.isInstalled() || cached != nil else { return [] }

        let status: DataStatus
        if let cached {
            if lastGeminiLiveCapturedAt == cached.capturedAt {
                status = .live(cached.capturedAt)
            } else {
                status = .cached(cached.capturedAt)
            }
        } else if let error = geminiUsageError {
            status = .error(error)
        } else {
            status = .noData(reason: "polling agy usage…")
        }

        return [Account(
            provider: .gemini,
            profileName: AntigravityProvider.defaultProfileName,
            email: "Antigravity (agy)",
            plan: cached?.plan ?? "agy",
            isActive: true,
            windows: cached?.projectedWindows() ?? [],
            status: status)]
    }

    private func pollGeminiUsageIfStale() {
        guard AntigravityProvider.isInstalled(),
              !geminiPollInFlight,
              lastGeminiPoll.map({ -$0.timeIntervalSinceNow >= 60 }) ?? true
        else { return }

        geminiPollInFlight = true
        Task { @MainActor in
            defer {
                geminiPollInFlight = false
                lastGeminiPoll = Date()
            }
            do {
                let snapshot = try await AntigravityProvider.fetchSnapshot()
                SnapshotCache.put(
                    accountID: AntigravityProvider.accountCacheKey,
                    snapshot: snapshot)
                if let cached = SnapshotCache.get(accountID: AntigravityProvider.accountCacheKey) {
                    lastGeminiLiveCapturedAt = cached.capturedAt
                }
                geminiUsageError = nil
                publishUsageErrors()
                rebuildAccounts()
            } catch {
                geminiUsageError = error.localizedDescription
                publishUsageErrors()
                rebuildAccounts()
            }
        }
    }

    private func publishUsageErrors() {
        let errors = [reconnectNotice, codexUsageError, claudeUsageError, geminiUsageError]
            .compactMap { $0 }
        lastError = errors.isEmpty ? nil : errors.joined(separator: " · ")
    }

    // MARK: - Claude login flow (add account without touching the CLI)

    @Published var pendingClaudeLogin: ClaudeOAuth.PendingLogin?
    private var callbackServer: ClaudeOAuth.CallbackServer?

    @Published private(set) var pendingCodexLogin: CodexLogin.Session?
    private var codexLoginProcess: Process?
    private var codexLoginErrorPipe: Pipe?
    private var cancelledCodexLoginID: UUID?
    private var restartCodexLoginAfterCancellation = false

    /// Browsers installed on this Mac that can open the login page. Each
    /// browser has its own cookie jar, so signing in from different browsers
    /// lets you add several Claude accounts without logging anything out.
    struct Browser: Identifiable, Hashable {
        let name: String
        let appURL: URL
        var id: URL { appURL }
    }

    var availableBrowsers: [Browser] {
        let handlers = NSWorkspace.shared.urlsForApplications(
            toOpen: URL(string: "https://claude.ai")!)
        return handlers.compactMap { url in
            let name = (url.deletingPathExtension().lastPathComponent)
            return Browser(name: name, appURL: url)
        }
        .sorted { $0.name < $1.name }
    }

    /// Chrome when installed (where these accounts are signed in), else the
    /// default browser.
    var preferredReconnectBrowser: Browser? {
        availableBrowsers.first { $0.appURL.lastPathComponent == "Google Chrome.app" }
    }

    /// Start the sign-in for a broken account's provider. Signing in with that
    /// account replaces its dead saved login in place. Codex's official login
    /// opens the default browser itself.
    func reconnect(_ account: Account) {
        switch account.provider {
        case .claude:
            beginClaudeLogin(
                browser: preferredReconnectBrowser,
                loginHint: account.email,
                pasteCode: true)
        case .codex: beginCodexLogin()
        case .gemini:
            lastGeminiPoll = nil
            pollGeminiUsageIfStale()
        }
        reconnectTargetEmail[account.provider] = account.email
    }

    /// Open the chosen browser on Claude's OAuth consent page — the same flow
    /// as `claude login`: a localhost listener catches the redirect
    /// automatically. If the port is taken we fall back to the paste variant.
    /// `pasteCode` forces the paste variant and copies the link: the approval
    /// may then happen in any browser window, and claude.ai shows the result
    /// (a code or an error) on the page instead of a redirect that can be lost.
    func beginClaudeLogin(
        browser: Browser? = nil,
        loginHint: String? = nil,
        pasteCode: Bool = false
    ) {
        reconnectTargetEmail[.claude] = nil
        callbackServer?.stop()
        callbackServer = nil
        logClaudeLogin("begin browser=\(browser?.name ?? "default") paste=\(pasteCode)")
        if !pasteCode {
            callbackServer = ClaudeOAuth.CallbackServer { [weak self] code, state in
                Task { @MainActor in
                    self?.logClaudeLogin("callback received state_empty=\(state.isEmpty)")
                    self?.completeClaudeLogin(pasted: "\(code)#\(state)")
                }
            }
        }
        let login = ClaudeOAuth.begin(
            usesCallback: callbackServer != nil,
            loginHint: loginHint)
        logClaudeLogin("pending uses_callback=\(login.usesCallback)")
        pendingClaudeLogin = login
        if pasteCode {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(login.url.absoluteString, forType: .string)
        }
        if let browser {
            NSWorkspace.shared.open(
                [login.url], withApplicationAt: browser.appURL,
                configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(login.url)
        }
    }

    /// Complete the login with the "code#state" string the user pasted.
    func completeClaudeLogin(pasted: String) {
        guard let login = pendingClaudeLogin else { return }
        Task { @MainActor in
            do {
                logClaudeLogin("exchange start uses_callback=\(login.usesCallback)")
                let tokens = try await ClaudeOAuth.exchange(pasted: pasted, login: login)
                logClaudeLogin("exchange ok")
                let profile = try await ClaudeOAuth.fetchProfile(token: tokens.accessToken)
                logClaudeLogin(
                    "profile ok email=\(profile.email ?? "unknown") uuid=\(profile.accountUuid)")
                try ClaudeOAuth.saveProfile(tokens: tokens, profile: profile)
                logClaudeLogin("save ok profile=\(profile.accountUuid.prefix(8))")
                pendingClaudeLogin = nil
                callbackServer?.stop()
                callbackServer = nil
                reconnectNotice = AccountPresentation.reconnectMismatch(
                    expected: reconnectTargetEmail[.claude],
                    signedIn: profile.email,
                    provider: .claude)
                reconnectTargetEmail[.claude] = nil
                publishUsageErrors()
                lastClaudePoll = nil  // pull limits for the new account now
                refresh()
            } catch {
                logClaudeLogin("failed \(error.localizedDescription)")
                lastError = error.localizedDescription
            }
        }
    }

    func cancelClaudeLogin() {
        logClaudeLogin("cancel")
        pendingClaudeLogin = nil
        callbackServer?.stop()
        callbackServer = nil
    }

    private func logClaudeLogin(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = ProfileStore.root.appending(path: "claude-login.log")
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path()) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                }
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Actions

    /// Authenticate another Codex account in a private CODEX_HOME. The active
    /// ~/.codex/auth.json is never touched, so the current CLI session remains
    /// active throughout the browser login.
    func beginCodexLogin() {
        guard pendingCodexLogin == nil else { return }
        reconnectTargetEmail[.codex] = nil

        var preparedSession: CodexLogin.Session?
        do {
            let session = try CodexLogin.prepare(in: ProfileStore.root)
            preparedSession = session
            let runner = try CodexLogin.makeProcess(for: session)
            pendingCodexLogin = session
            codexLoginProcess = runner.process
            codexLoginErrorPipe = runner.errorPipe
            cancelledCodexLoginID = nil
            restartCodexLoginAfterCancellation = false

            runner.process.terminationHandler = { [weak self] process in
                let errorData = runner.errorPipe.fileHandleForReading
                    .readDataToEndOfFile()
                let errorText = String(data: errorData, encoding: .utf8) ?? ""
                Task { @MainActor [weak self] in
                    self?.finishCodexLogin(
                        session: session,
                        exitStatus: process.terminationStatus,
                        errorText: errorText)
                }
            }
            try runner.process.run()
        } catch {
            if let preparedSession { CodexLogin.cleanup(preparedSession) }
            pendingCodexLogin = nil
            codexLoginProcess = nil
            codexLoginErrorPipe = nil
            lastError = error.localizedDescription
        }
    }

    func cancelCodexLogin() {
        restartCodexLoginAfterCancellation = false
        stopCodexLogin()
    }

    func restartCodexLogin() {
        guard pendingCodexLogin != nil else {
            beginCodexLogin()
            return
        }
        restartCodexLoginAfterCancellation = true
        stopCodexLogin()
    }

    private func stopCodexLogin() {
        guard let session = pendingCodexLogin else { return }
        cancelledCodexLoginID = session.id
        if let process = codexLoginProcess, process.isRunning {
            process.terminate()
        } else {
            finishCodexLogin(session: session, exitStatus: -1, errorText: "")
        }
    }

    private func finishCodexLogin(
        session: CodexLogin.Session,
        exitStatus: Int32,
        errorText: String
    ) {
        guard pendingCodexLogin?.id == session.id else {
            CodexLogin.cleanup(session)
            return
        }

        defer {
            let shouldRestart = restartCodexLoginAfterCancellation
            CodexLogin.cleanup(session)
            pendingCodexLogin = nil
            codexLoginProcess = nil
            codexLoginErrorPipe = nil
            cancelledCodexLoginID = nil
            restartCodexLoginAfterCancellation = false
            if shouldRestart {
                Task { @MainActor [weak self] in self?.beginCodexLogin() }
            }
        }

        if cancelledCodexLoginID == session.id { return }

        guard exitStatus == 0,
              let identity = CodexProvider.identity(at: session.authFile) else {
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            lastError = detail.isEmpty
                ? "Codex sign-in did not complete. Please try again."
                : String(detail.suffix(300))
            return
        }

        do {
            let name = AccountPresentation.codexProfileName(
                email: identity.email,
                accountID: identity.accountID,
                existingAccountIDsByName: existingCodexIdentities())
            try ProfileStore.importCredential(
                .codex,
                from: session.authFile,
                as: name)
            reconnectNotice = AccountPresentation.reconnectMismatch(
                expected: reconnectTargetEmail[.codex],
                signedIn: identity.email,
                provider: .codex)
            reconnectTargetEmail[.codex] = nil
            publishUsageErrors()
            refresh()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func existingCodexIdentities() -> [String: String] {
        var result: [String: String] = [:]
        for name in ProfileStore.listProfiles(.codex) {
            result[name] = CodexProvider.accountIdentity(
                at: ProfileStore.profileFile(.codex, name))
                ?? "unreadable:\(name)"
        }
        return result
    }

    /// Saved Claude and Codex profiles that AI Meter owns on disk and can
    /// remove without touching the CLI's own active credential files.
    func canRemove(_ account: Account) -> Bool {
        switch account.provider {
        case .claude:
            return ClaudeProfileStore.record(accountUUID: account.profileName) != nil
        case .codex:
            return ProfileStore.listProfiles(.codex).contains(account.profileName)
        case .gemini:
            return false
        }
    }

    var removableAccounts: [Account] {
        accounts.filter { canRemove($0) }
    }

    func removeAccount(_ account: Account) {
        switch account.provider {
        case .claude:
            let uuid = account.profileName
            let activeUUID = ClaudeProvider.identity()?.accountUuid
            do {
                try ClaudeProfileStore.remove(accountUUID: uuid)
                claudeProfileErrorsByUUID.removeValue(forKey: uuid)
                claudeOAuthReconnectUUIDs.remove(uuid)
                if uuid != activeUUID {
                    SnapshotCache.remove(accountID: "claude:\(uuid)")
                    let statuslineFile = ClaudeProvider.statuslineByAccountDirectory()
                        .appending(path: "\(uuid).json")
                    try? FileManager.default.removeItem(at: statuslineFile)
                }
                rebuildAccounts()
            } catch {
                lastError = "Remove Claude account: \(error.localizedDescription)"
            }
        case .codex:
            let profileName = account.profileName
            let credential = ProfileStore.profileFile(.codex, profileName)
            let savedID = CodexProvider.accountIdentity(at: credential)
            let activeID = CodexProvider.accountIdentity(
                at: ProfileStore.activeCredentialPath(.codex))
            do {
                try ProfileStore.removeProfile(.codex, name: profileName)
                if let savedID {
                    codexProfileErrorsByAccountID.removeValue(forKey: savedID)
                    lastCodexProfilePoll.removeValue(forKey: savedID)
                    if savedID != activeID {
                        SnapshotCache.remove(accountID: savedID)
                    }
                }
                rebuildAccounts()
            } catch {
                lastError = "Remove Codex account: \(error.localizedDescription)"
            }
        case .gemini:
            break
        }
    }

    /// The account with the most headroom, among those we have real data for.
    var recommended: Account? {
        accounts
            .filter { $0.headroom != nil }
            .max { ($0.headroom ?? 0) < ($1.headroom ?? 0) }
    }

    // No import-current or switch actions: both would share one login between
    // AI Meter and a CLI, and `codex logout` revokes that login server-side.
    // Accounts are added only through the isolated sign-in flows above; use
    // `codex login` / `claude` to change the CLI account.
}
