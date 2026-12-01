import Foundation

private func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String
) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func window(
    _ label: String,
    minutes: Int,
    used: Double,
    resetsAt: Date? = nil
) -> UsageWindow {
    UsageWindow(
        label: label,
        usedPercent: used,
        windowMinutes: minutes,
        resetsAt: resetsAt)
}

private func account(
    _ provider: ProviderKind,
    _ name: String,
    active: Bool,
    windows: [UsageWindow],
    status: DataStatus = .live(Date(timeIntervalSince1970: 1))
) -> Account {
    Account(
        provider: provider,
        profileName: name,
        email: "\(name)@example.com",
        plan: "pro",
        isActive: active,
        windows: windows,
        status: status)
}

@main
enum AccountPresentationHarness {
    static func main() {
        let grouped = AccountPresentation.groups([
            account(.codex, "codex-active", active: true, windows: []),
            account(.claude, "claude-other", active: false, windows: []),
            account(.claude, "claude-active", active: true, windows: []),
        ])
        expect(grouped.map(\.provider) == [.claude, .codex],
               "providers should be ordered Claude then Codex")
        expect(grouped[0].active?.profileName == "claude-active",
               "Claude active account should be partitioned")
        expect(grouped[0].inactive.map(\.profileName) == ["claude-other"],
               "Claude inactive accounts should remain visible")

        let fiveHour = window("5h", minutes: 300, used: 25)
        let weekly = window("Weekly", minutes: 10_080, used: 49)
        let claude = account(
            .claude, "claude", active: true,
            windows: [fiveHour, weekly])
        let primary = AccountPresentation.primaryWindow(for: claude)
        let short = AccountPresentation.shortWindow(
            for: claude, excluding: primary)
        expect(primary?.label == "Weekly", "weekly should be primary")
        expect(primary?.remainingPercent == 51,
               "weekly should expose remaining capacity")
        expect(short?.label == "5h", "5h should be secondary")
        expect(short?.remainingPercent == 75,
               "5h should expose remaining capacity")

        let fable = window("Fable wk", minutes: 10_080, used: 64)
        let claudeWithFable = account(
            .claude, "claude-fable", active: false,
            windows: [fiveHour, weekly, fable])
        let activeClaudeWithFable = account(
            .claude, "claude-fable-active", active: true,
            windows: [fiveHour, weekly, fable])
        expect(
            AccountPresentation.detailWindows(for: claudeWithFable).map(\.label)
                == ["Weekly", "5h", "Fable wk"],
            "clicked account detail should include model-specific windows")

        let onlyShort = account(
            .codex, "single", active: true, windows: [fiveHour])
        let onlyPrimary = AccountPresentation.primaryWindow(for: onlyShort)
        expect(
            AccountPresentation.shortWindow(
                for: onlyShort, excluding: onlyPrimary) == nil,
            "a single window should not be duplicated")

        let daily = window("Daily", minutes: 1_440, used: 40)
        let dailyAccount = account(
            .codex, "daily", active: true,
            windows: [fiveHour, daily])
        expect(
            AccountPresentation.primaryWindow(for: dailyAccount)?.label == "Daily",
            "the longest available window should be primary")

        let inactive = account(.claude, "inactive", active: false, windows: [
            window("Weekly", minutes: 10_080, used: 99),
        ])
        expect(
            AccountPresentation.activeRemaining(
                for: .claude, in: [claude, inactive]) == 75,
            "menu reading should use the active account's hourly window")

        let codex = account(.codex, "codex", active: true, windows: [
            window("Weekly", minutes: 10_080, used: 55),
        ])
        expect(
            AccountPresentation.menuLabel(for: [claude, codex])
                == "A 75 · C 45",
            "default menu label should stay compact")

        let codexHourly = account(.codex, "codex-hourly", active: true, windows: [
            window("5h", minutes: 300, used: 30),
            window("Weekly", minutes: 10_080, used: 55),
        ])
        expect(
            AccountPresentation.menuLabel(for: [claude, codexHourly])
                == "A 75 · C 45",
            "default menu label should ignore Codex short windows")

        let claudeWithoutWeekly = account(
            .claude, "claude-short-only", active: true, windows: [fiveHour])
        expect(
            AccountPresentation.menuLabel(for: [claudeWithoutWeekly])
                == "A 75",
            "default menu label should not reserve space for hidden metrics")

        let authFailedClaude = account(
            .claude,
            "auth-failed-claude",
            active: true,
            windows: [window("5h", minutes: 300, used: 0)],
            status: .error("OAuth login expired"))
        expect(
            AccountPresentation.menuLabel(for: [authFailedClaude, codex])
                == "A — · C 45",
            "auth-failed Claude accounts should not expose stale cached usage")

        let reconnectAt = Date(timeIntervalSince1970: 1)
        let reconnectClaude = account(
            .claude,
            "reconnect-claude",
            active: true,
            windows: [fiveHour, weekly],
            status: .reconnectRequired(
                "AI Meter connection expired. Reconnect this Claude account.",
                cachedAt: reconnectAt))
        expect(
            reconnectClaude.status.isUsable,
            "reconnect-required accounts with cached usage should remain usable")
        expect(
            reconnectClaude.status.description
                .contains("AI Meter connection expired"),
            "reconnect-required status should explain the app profile problem")
        expect(
            !reconnectClaude.status.description.contains("OAuth"),
            "reconnect-required status should not leak OAuth internals")
        expect(
            AccountPresentation.menuLabel(for: [reconnectClaude, codex])
                == "A 75 · C 45",
            "reconnect-required Claude accounts should keep cached usage in the menu")

        expect(
            AccountPresentation.menuLabel(for: [codex]) == "C 45",
            "Codex-only menu labels should stay compact")

        let allMetrics = MenuBarSelection(
            showsClaudeFiveHour: true,
            showsClaudeWeekly: true,
            showsClaudeFable: true,
            showsCodexWeekly: true)
        expect(
            AccountPresentation.menuLabel(
                for: [activeClaudeWithFable, codex], selection: allMetrics)
                == "A 5h 75 · W 51 · F 36 · C 45",
            "all selected limits should be explicit")

        let gemini = account(.gemini, "antigravity", active: true, windows: [
            window("5h", minutes: 300, used: 7),
            window("Weekly", minutes: 10_080, used: 3),
            window("3P 5h", minutes: 300, used: 0),
            window("3P wk", minutes: 10_080, used: 0),
        ])
        let groupedWithGemini = AccountPresentation.groups([claude, codex, gemini])
        expect(groupedWithGemini.map(\.provider) == [.claude, .codex, .gemini],
               "Gemini group should appear after Claude and Codex when present")
        expect(
            AccountPresentation.menuLabel(for: [claude, codex, gemini])
                == "A 75 · C 45 · G 93",
            "default menu label should include Gemini 5h when agy is present")
        let withGeminiBoth = MenuBarSelection(
            showsClaudeFiveHour: true,
            showsClaudeWeekly: false,
            showsClaudeFable: false,
            showsCodexWeekly: true,
            showsGeminiFiveHour: true,
            showsGeminiWeekly: true)
        expect(
            AccountPresentation.menuLabel(
                for: [claude, codex, gemini], selection: withGeminiBoth)
                == "A 75 · C 45 · G 5h 93 · W 97",
            "selecting both Gemini metrics should label 5h and W explicitly")
        let erroredFableClaude = account(
            .claude, "errored-fable", active: true,
            windows: [fiveHour, weekly, fable],
            status: .error("OAuth expired"))
        expect(
            AccountPresentation.menuLabel(
                for: [erroredFableClaude], selection: allMetrics)
                == "A 5h — · W — · F —",
            "errored Claude accounts must not leak stale Fable percentages into the menu bar")

        let dualFableClaude = account(
            .claude, "dual-fable", active: true,
            windows: [
                fiveHour,
                weekly,
                window("Fable wk", minutes: 10_080, used: 0),
                window("Fable 5.2 wk", minutes: 10_080, used: 74),
            ])
        expect(
            AccountPresentation.menuLabel(
                for: [dualFableClaude], selection: allMetrics)
                == "A 5h 75 · W 51 · F 26",
            "menu bar Fable metric should report the most constrained Fable bucket")

        let weeklyOnly = MenuBarSelection(
            showsClaudeFiveHour: false,
            showsClaudeWeekly: true,
            showsClaudeFable: false,
            showsCodexWeekly: false)
        expect(
            AccountPresentation.menuLabel(
                for: [claude, codex], selection: weeklyOnly)
                == "A W 51",
            "Claude weekly alone should retain its window label")

        let noMetrics = MenuBarSelection(
            showsClaudeFiveHour: false,
            showsClaudeWeekly: false,
            showsClaudeFable: false,
            showsCodexWeekly: false)
        expect(
            AccountPresentation.menuLabel(
                for: [claude, codex], selection: noMetrics) == nil,
            "turning every metric off should leave only the gauge icon")

        let resetWindow = window(
            "Weekly",
            minutes: 10_080,
            used: 20,
            resetsAt: Date().addingTimeInterval(48 * 60 * 60))
        let resetSummary = AccountPresentation.resetSummary(for: resetWindow)
        expect(resetSummary.contains(" · "),
               "reset summary should include countdown and date/time")
        expect(AccountPresentation.resetSummary(for: weekly) == "—",
               "missing reset time should remain explicit")

        expect(
            AccountPresentation.codexProfileName(
                email: "river@example.com",
                accountID: "new-account",
                existingAccountIDsByName: [:]) == "river-example-com",
            "Codex profile names should include the full email domain")
        expect(
            AccountPresentation.codexProfileName(
                email: "river@example.com",
                accountID: "new-account",
                existingAccountIDsByName: ["river-example-com": "other-account"])
                == "river-example-com-2",
            "Codex profile names should not overwrite a different account")
        expect(
            AccountPresentation.codexProfileName(
                email: "renamed@example.com",
                accountID: "same-account",
                existingAccountIDsByName: ["already-saved": "same-account"])
                == "already-saved",
            "an already saved Codex identity should reuse its profile")
        expect(
            AccountPresentation.resetDetail(for: weekly)
                == "Available after using this account",
            "missing reset timestamps should use actionable copy")
        expect(
            AccountPresentation.resetDetail(for: resetWindow)
                .contains(" · "),
            "available reset details should contain countdown and date/time")

        // Broken accounts must be unmistakable on the card itself: a dead
        // login otherwise renders stale numbers that look perfectly healthy.
        expect(AccountPresentation.needsReconnect(reconnectClaude),
               "a reconnect-required account should be flagged as broken")
        expect(!AccountPresentation.needsReconnect(codex),
               "a live account should not be flagged as broken")
        let cachedOnly = account(
            .claude, "cached-claude", active: false, windows: [fiveHour],
            status: .cached(Date(timeIntervalSince1970: 1)))
        expect(!AccountPresentation.needsReconnect(cachedOnly),
               "an old but healthy reading is not a broken login")

        // Reconnect signs in whichever account the browser is using; say so
        // when that is not the card that was clicked.
        expect(AccountPresentation.reconnectMismatch(
                   expected: "the@chaos.one", signedIn: "river@ultima.inc", provider: .claude)
                   == "You signed in as river@ultima.inc, not the@chaos.one. In Chrome, switch claude.ai to the@chaos.one, then click Reconnect again.",
               "a Claude sign-in as the wrong account should say which one and how to fix it")
        expect(AccountPresentation.reconnectMismatch(
                   expected: "The@Chaos.one", signedIn: "the@chaos.one", provider: .claude) == nil,
               "the right account (any letter case) is not a mismatch")
        expect(AccountPresentation.reconnectMismatch(
                   expected: nil, signedIn: "river@ultima.inc", provider: .codex) == nil,
               "a plain Add account (no target) is never a mismatch")
        expect(AccountPresentation.reconnectMismatch(
                   expected: "the@chaos.one", signedIn: "river@ultima.inc", provider: .codex)?
                   .contains("switch chatgpt.com to the@chaos.one") == true,
               "a Codex mismatch should point at chatgpt.com")

        print("PASS: account presentation")
    }
}
