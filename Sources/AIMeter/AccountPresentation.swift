import Foundation

struct ProviderAccountGroup: Identifiable {
    var id: ProviderKind { provider }
    let provider: ProviderKind
    let active: Account?
    let inactive: [Account]
}

enum AccountPresentation {
    static func groups(_ accounts: [Account]) -> [ProviderAccountGroup] {
        var order: [ProviderKind] = [.claude, .codex]
        if accounts.contains(where: { $0.provider == .gemini }) {
            order.append(.gemini)
        }
        return order.map { provider in
            let matching = accounts.filter { $0.provider == provider }
            return ProviderAccountGroup(
                provider: provider,
                active: matching.first(where: \.isActive),
                inactive: matching.filter { !$0.isActive })
        }
    }

    /// A dead login: the card must say so instead of showing stale numbers
    /// that look healthy. An old-but-valid reading is not broken.
    static func needsReconnect(_ account: Account) -> Bool {
        if case .reconnectRequired = account.status { return true }
        return false
    }

    /// Reconnect signs in whichever account the browser session is using, so
    /// a different account than the clicked card is easy to miss.
    static func reconnectMismatch(
        expected: String?, signedIn: String?, provider: ProviderKind
    ) -> String? {
        guard let expected, let signedIn,
              expected.lowercased() != signedIn.lowercased()
        else { return nil }
        let site: String
        switch provider {
        case .claude: site = "claude.ai"
        case .codex: site = "chatgpt.com"
        case .gemini: site = "antigravity"
        }
        return "You signed in as \(signedIn), not \(expected). In Chrome, switch \(site) to \(expected), then click Reconnect again."
    }

    static func primaryWindow(for account: Account) -> UsageWindow? {
        account.longWindow
            ?? account.windows.max(by: { $0.windowMinutes < $1.windowMinutes })
    }

    static func shortWindow(
        for account: Account,
        excluding primary: UsageWindow?
    ) -> UsageWindow? {
        guard let short = account.shortWindow,
              short.id != primary?.id else { return nil }
        return short
    }

    static func detailWindows(for account: Account) -> [UsageWindow] {
        let primary = primaryWindow(for: account)
        let short = shortWindow(for: account, excluding: primary)
        var windows = [primary, short].compactMap { $0 }
        let featuredIDs = Set(windows.map(\.id))
        windows.append(contentsOf: account.windows.filter {
            !featuredIDs.contains($0.id)
        })
        return windows
    }

    static func activeRemaining(
        for provider: ProviderKind,
        in accounts: [Account]
    ) -> Int? {
        guard let active = accounts.first(where: {
            $0.provider == provider && $0.isActive
        }) else { return nil }
        return active.shortWindow.map {
            Int($0.remainingPercent.rounded())
        }
    }

    static func menuLabel(
        for accounts: [Account],
        selection: MenuBarSelection = .standard
    ) -> String? {
        var parts: [String] = []
        if let claude = accounts.first(where: {
            $0.provider == .claude && $0.isActive
        }) {
            var hasClaudeMetric = false
            let selectedClaudeMetricCount = [
                selection.showsClaudeFiveHour,
                selection.showsClaudeWeekly,
                selection.showsClaudeFable,
            ].filter { $0 }.count
            if selection.showsClaudeFiveHour {
                let value = remaining(in: claude, windowMinutes: 300)
                    .map(String.init) ?? "—"
                parts.append(
                    selectedClaudeMetricCount > 1
                        ? "A 5h \(value)"
                        : "A \(value)")
                hasClaudeMetric = true
            }
            if selection.showsClaudeWeekly {
                let value = remaining(in: claude, windowMinutes: 10_080)
                    .map(String.init) ?? "—"
                parts.append(hasClaudeMetric
                    ? "W \(value)"
                    : "A W \(value)")
                hasClaudeMetric = true
            }
            if selection.showsClaudeFable {
                let value = fableRemaining(in: claude)
                    .map(String.init) ?? "—"
                parts.append(hasClaudeMetric
                    ? "F \(value)"
                    : "A F \(value)")
            }
        }
        if selection.showsCodexWeekly,
           let codex = accounts.first(where: {
            $0.provider == .codex && $0.isActive
           }) {
            let weekly = remaining(
                in: codex, windowMinutes: 10_080)
                .map(String.init) ?? "—"
            parts.append("C \(weekly)")
        }
        if let gemini = accounts.first(where: {
            $0.provider == .gemini && $0.isActive
        }) {
            var hasGeminiMetric = false
            let selectedGeminiMetricCount = [
                selection.showsGeminiFiveHour,
                selection.showsGeminiWeekly,
            ].filter { $0 }.count
            if selection.showsGeminiFiveHour {
                let value = remaining(in: gemini, windowMinutes: 300)
                    .map(String.init) ?? "—"
                parts.append(
                    selectedGeminiMetricCount > 1
                        ? "G 5h \(value)"
                        : "G \(value)")
                hasGeminiMetric = true
            }
            if selection.showsGeminiWeekly {
                let value = remaining(in: gemini, windowMinutes: 10_080)
                    .map(String.init) ?? "—"
                parts.append(hasGeminiMetric
                    ? "W \(value)"
                    : "G W \(value)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func remaining(
        in account: Account,
        windowMinutes: Int
    ) -> Int? {
        guard account.status.isUsable else { return nil }
        return account.windows.first(where: {
            $0.windowMinutes == windowMinutes
        }).map {
            Int($0.remainingPercent.rounded())
        }
    }

    private static func fableRemaining(in account: Account) -> Int? {
        guard account.status.isUsable else { return nil }
        // When multiple Fable buckets exist (e.g. Fable 5 and Fable 5.2), show
        // the most constrained (lowest remaining) bucket so the menu bar reflects
        // the active bottleneck.
        return account.windows
            .filter { $0.label.localizedCaseInsensitiveContains("fable") }
            .min { $0.remainingPercent < $1.remainingPercent }
            .map { Int($0.remainingPercent.rounded()) }
    }

    static func resetSummary(for window: UsageWindow) -> String {
        guard window.resetsAt != nil else { return "—" }
        return "\(window.resetsInDescription) · \(window.resetsAtDescription)"
    }

    static func resetDetail(for window: UsageWindow) -> String {
        guard window.resetsAt != nil else {
            return "Available after using this account"
        }
        return resetSummary(for: window)
    }

    static func codexProfileName(
        email: String?,
        accountID: String,
        existingAccountIDsByName: [String: String]
    ) -> String {
        if let saved = existingAccountIDsByName.keys.sorted().first(where: {
            existingAccountIDsByName[$0] == accountID
        }) {
            return saved
        }

        let source = (email?.isEmpty == false ? email! : String(accountID.prefix(8)))
            .lowercased()
        let normalized = String(source.map { character in
            character.isLetter || character.isNumber ? character : "-"
        })
        let base = normalized.split(separator: "-")
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let preferred = base.isEmpty ? String(accountID.prefix(8)) : base

        guard existingAccountIDsByName[preferred] != nil else { return preferred }
        var suffix = 2
        while existingAccountIDsByName["\(preferred)-\(suffix)"] != nil {
            suffix += 1
        }
        return "\(preferred)-\(suffix)"
    }

}
