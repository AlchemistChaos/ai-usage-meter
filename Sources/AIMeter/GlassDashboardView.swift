import SwiftUI

private struct DashboardContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct GlassDashboardView: View {
    @ObservedObject var manager: AccountManager
    @State private var contentHeight: CGFloat = 360
    @State private var blurEmails = false
    @AppStorage(MenuBarPreferenceKey.claudeFiveHour, store: AppPreferences.store)
    private var showsClaudeFiveHour = MenuBarSelection.standard.showsClaudeFiveHour
    @AppStorage(MenuBarPreferenceKey.claudeWeekly, store: AppPreferences.store)
    private var showsClaudeWeekly = MenuBarSelection.standard.showsClaudeWeekly
    @AppStorage(MenuBarPreferenceKey.claudeFable, store: AppPreferences.store)
    private var showsClaudeFable = MenuBarSelection.standard.showsClaudeFable
    @AppStorage(MenuBarPreferenceKey.codexWeekly, store: AppPreferences.store)
    private var showsCodexWeekly = MenuBarSelection.standard.showsCodexWeekly
    @AppStorage(MenuBarPreferenceKey.geminiFiveHour, store: AppPreferences.store)
    private var showsGeminiFiveHour = MenuBarSelection.standard.showsGeminiFiveHour
    @AppStorage(MenuBarPreferenceKey.geminiWeekly, store: AppPreferences.store)
    private var showsGeminiWeekly = MenuBarSelection.standard.showsGeminiWeekly
    private let maxDashboardHeight: CGFloat = 680
    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 6),
        count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                header
                if hasTransientStatus {
                    DashboardTransientStatus(manager: manager)
                }
                ForEach(AccountPresentation.groups(manager.accounts)) { group in
                    ProviderGlassSection(
                        group: group,
                        manager: manager,
                        blurEmails: blurEmails,
                        columns: columns)
                }
            }
            .padding(13)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: DashboardContentHeightKey.self,
                        value: geometry.size.height)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(contentHeight <= maxDashboardHeight)
        .frame(width: 500, height: min(contentHeight, maxDashboardHeight))
        .onPreferenceChange(DashboardContentHeightKey.self) { measuredHeight in
            guard measuredHeight > 0 else { return }
            contentHeight = ceil(measuredHeight)
        }
        .background {
            ZStack {
                NativeGlassBackground()
                    .allowsHitTesting(false)
                LinearGradient(
                    colors: [
                        Color(red: 0.12, green: 0.14, blue: 0.20).opacity(0.20),
                        Color.black.opacity(0.16),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var hasTransientStatus: Bool {
        manager.pendingCodexLogin != nil
            || manager.pendingClaudeLogin != nil
            || manager.lastError != nil
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Usage")
                .font(.system(size: 10, weight: .semibold))
            Spacer()
            if let date = manager.lastRefresh {
                Text("Updated \(date.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            BlurButton(isBlurred: blurEmails) {
                blurEmails.toggle()
            }
            Button { manager.refresh() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .help("Refresh")

            Menu {
                Menu("Add Anthropic account") {
                    Button("Default browser") {
                        manager.beginClaudeLogin()
                    }
                    Divider()
                    ForEach(manager.availableBrowsers) { browser in
                        Button(browser.name) {
                            manager.beginClaudeLogin(browser: browser)
                        }
                    }
                }
                .disabled(manager.pendingCodexLogin != nil)

                if manager.pendingCodexLogin == nil {
                    Button("Add OpenAI Codex account") {
                        manager.beginCodexLogin()
                    }
                } else {
                    Button("Restart OpenAI Codex sign-in") {
                        manager.restartCodexLogin()
                    }
                }

                if !manager.removableAccounts.isEmpty {
                    Menu("Remove account") {
                        ForEach(manager.removableAccounts) { account in
                            Button(
                                "\(account.label) (\(account.provider.displayName))",
                                role: .destructive
                            ) {
                                manager.removeAccount(account)
                            }
                        }
                    }
                }

                Divider()

                Menu("Menu bar") {
                    Toggle("Claude 5-hour", isOn: $showsClaudeFiveHour)
                    Toggle("Claude weekly", isOn: $showsClaudeWeekly)
                    Toggle("Claude Fable", isOn: $showsClaudeFable)
                    Toggle("Codex weekly", isOn: $showsCodexWeekly)
                    Toggle("Gemini 5-hour", isOn: $showsGeminiFiveHour)
                    Toggle("Gemini weekly", isOn: $showsGeminiWeekly)
                }

                Divider()

                Toggle("Launch at login", isOn: launchAtLogin)
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Settings")
            .help("Settings")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .help("Quit")
        }
    }

    private var launchAtLogin: Binding<Bool> {
        Binding(
            get: { LaunchAtLoginBridge.isEnabled },
            set: { enabled in
                do {
                    try LaunchAtLoginBridge.setEnabled(enabled)
                } catch {
                    manager.lastError =
                        "Launch at login: \(error.localizedDescription)"
                }
            })
    }
}

private struct ProviderGlassSection: View {
    let group: ProviderAccountGroup
    @ObservedObject var manager: AccountManager
    let blurEmails: Bool
    let columns: [GridItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ProviderHeader(provider: group.provider)
                .padding(.horizontal, 2)

            if let active = group.active {
                ActiveAccountCard(
                    account: active,
                    blurEmails: blurEmails,
                    canRemove: manager.canRemove(active),
                    onReconnect: { manager.reconnect(active) },
                    onRemove: { manager.removeAccount(active) })
            }

            if !group.inactive.isEmpty {
                HStack {
                    Text("OTHER ACCOUNTS")
                    Spacer()
                    Text("\(group.inactive.count)")
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(group.inactive) { account in
                        CompactAccountCard(
                            account: account,
                            blurEmails: blurEmails,
                            canRemove: manager.canRemove(account),
                            onReconnect: { manager.reconnect(account) },
                            onRemove: { manager.removeAccount(account) })
                    }
                }
            }

            if group.active == nil && group.inactive.isEmpty {
                Text("No \(group.provider.displayName) accounts yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
        }
        .padding(9)
        .background(providerBackground)
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(.white.opacity(0.10), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 7)
    }

    private var providerBackground: AnyShapeStyle {
        let tint: Color
        switch group.provider {
        case .claude:
            tint = Color(red: 0.84, green: 0.42, blue: 0.25)
        case .codex:
            tint = Color(red: 0.31, green: 0.47, blue: 0.95)
        case .gemini:
            tint = Color(red: 0.16, green: 0.68, blue: 0.72)
        }
        return AnyShapeStyle(LinearGradient(
            colors: [tint.opacity(0.17), .white.opacity(0.035)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing))
    }
}

private struct BlurButton: View {
    let isBlurred: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isBlurred ? "eye.slash" : "eye")
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.white.opacity(isBlurred ? 0.13 : 0.08))
            .overlay {
                Capsule()
                    .stroke(.white.opacity(0.14), lineWidth: 1)
            }
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isBlurred ? "Show emails" : "Blur emails")
        .help(isBlurred ? "Show emails" : "Blur emails")
    }
}

private struct EmailLabel: View {
    let text: String
    let blurEmails: Bool
    let font: Font

    var body: some View {
        let shouldBlur = blurEmails && text.contains("@")

        Text(text)
            .font(font)
            .lineLimit(1)
            .blur(radius: shouldBlur ? 7 : 0)
            .opacity(shouldBlur ? 0.64 : 1)
            .animation(.easeInOut(duration: 0.14), value: shouldBlur)
            .help(shouldBlur ? "Email hidden" : text)
            .accessibilityLabel(shouldBlur ? "Email hidden" : text)
    }
}

private struct ProviderHeader: View {
    let provider: ProviderKind

    private var title: String {
        switch provider {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        }
    }

    private var sourceSubtitle: String {
        switch provider {
        case .claude: return "API usage"
        case .codex: return "Local logs"
        case .gemini: return "Antigravity CLI"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)

            Spacer()

            Text(sourceSubtitle)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ActiveAccountCard: View {
    let account: Account
    let blurEmails: Bool
    let canRemove: Bool
    let onReconnect: () -> Void
    let onRemove: () -> Void

    private var showsMissingFableHint: Bool {
        account.provider == .claude
            && account.oauthNeedsReconnect
            && !account.windows.contains(where: {
                $0.label.localizedCaseInsensitiveContains("fable")
            })
    }

    var body: some View {
        let broken = AccountPresentation.needsReconnect(account)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(red: 0.36, green: 0.94, blue: 0.64))
                    .frame(width: 7, height: 7)
                    .shadow(color: Color.green.opacity(0.75), radius: 4)
                    .accessibilityLabel("Active CLI account")
                    .help("Active CLI account")
                EmailLabel(
                    text: account.label,
                    blurEmails: blurEmails,
                    font: .system(size: 11, weight: .semibold))
                PlanBadge(plan: account.plan)
                Spacer()
                if broken {
                    ReconnectButton(onReconnect: onReconnect)
                } else if account.oauthNeedsReconnect {
                    ScopedReconnectButton(onReconnect: onReconnect)
                } else {
                    Text(account.status.description)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if account.windows.isEmpty {
                Text(account.status.description)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(account.windows) { window in
                    ActiveWindowRow(window: window)
                }
                .opacity(broken ? 0.4 : 1)

                if showsMissingFableHint {
                    HStack(spacing: 7) {
                        Text("Fable wk")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)
                            .lineLimit(1)
                        Text("OAuth expired — click Reconnect Fable to track live 5h & Fable limits")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange.opacity(0.9))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(.black.opacity(0.28))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(.white.opacity(0.065), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .modifier(BrokenAccountHighlight(isBroken: broken, cornerRadius: 11))
        .contextMenu {
            if account.provider != .gemini {
                Button("Reconnect", action: onReconnect)
            }
            if canRemove {
                Divider()
                Button("Remove Account", role: .destructive, action: onRemove)
            }
        }
    }
}

/// The broken card's call to action: starts that provider's sign-in in the
/// browser, so fixing a dead login is one click.
private struct ReconnectButton: View {
    let onReconnect: () -> Void

    var body: some View {
        Button("Reconnect", action: onReconnect)
            .buttonStyle(.plain)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.red.opacity(0.85)))
            .help("Sign in to this account again in the browser")
    }
}

/// Shown when statusline usage (5h/Weekly) is still healthy, but AI Meter's
/// own Claude OAuth login expired so model-scoped limits (like Fable) cannot
/// refresh until the account is reconnected.
private struct ScopedReconnectButton: View {
    let onReconnect: () -> Void
    var compact = false

    var body: some View {
        Button(compact ? "Fable ↻" : "Reconnect Fable", action: onReconnect)
            .buttonStyle(.plain)
            .font(.system(size: compact ? 8 : 8.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.orange.opacity(0.85)))
            .help("AI Meter's OAuth token expired — reconnect to track Fable & model-scoped limits")
    }
}

/// Red border + glow for an account whose login is dead, so stale numbers
/// can never pass for a healthy reading.
private struct BrokenAccountHighlight: ViewModifier {
    let isBroken: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                if isBroken {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.red.opacity(0.9), lineWidth: 1.5)
                }
            }
            .shadow(color: isBroken ? Color.red.opacity(0.6) : .clear, radius: 5)
    }
}

private struct ActiveWindowRow: View {
    let window: UsageWindow

    var body: some View {
        HStack(spacing: 7) {
            Text(window.label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
                .lineLimit(1)
            RemainingBar(remaining: window.remainingPercent, height: 4)
            Text("\(Int(window.remainingPercent.rounded()))% left")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(width: 57, alignment: .trailing)
            Text(AccountPresentation.resetSummary(for: window))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 108, alignment: .trailing)
                .lineLimit(1)
        }
    }
}

private struct CompactAccountCard: View {
    let account: Account
    let blurEmails: Bool
    let canRemove: Bool
    let onReconnect: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false
    @State private var showingResetDetails = false

    var body: some View {
        let primary = AccountPresentation.primaryWindow(for: account)
        let short = AccountPresentation.shortWindow(
            for: account,
            excluding: primary)
        let broken = AccountPresentation.needsReconnect(account)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                EmailLabel(
                    text: account.label,
                    blurEmails: blurEmails,
                    font: .system(size: 9, weight: .semibold))
                Spacer(minLength: 2)
                PlanBadge(plan: account.plan, compact: true)
            }

            if let primary {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int(primary.remainingPercent.rounded()))%")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .opacity(broken ? 0.4 : 1)
                    Spacer(minLength: 2)
                    if broken {
                        ReconnectButton(onReconnect: onReconnect)
                    } else if account.oauthNeedsReconnect {
                        ScopedReconnectButton(onReconnect: onReconnect, compact: true)
                    } else {
                        Text(primary.windowMinutes >= 7 * 24 * 60
                             ? "weekly left"
                             : "\(primary.label) left")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                RemainingBar(remaining: primary.remainingPercent, height: 5)
                    .opacity(broken ? 0.4 : 1)

                if let short {
                    HStack(spacing: 5) {
                        Text(short.label)
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, alignment: .leading)
                        RemainingBar(remaining: short.remainingPercent, height: 3)
                        Text("\(Int(short.remainingPercent.rounded()))%")
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 25, alignment: .trailing)
                    }
                    .opacity(broken ? 0.4 : 1)
                }
            } else if broken {
                ReconnectButton(onReconnect: onReconnect)
            } else if account.oauthNeedsReconnect {
                VStack(alignment: .leading, spacing: 4) {
                    ScopedReconnectButton(onReconnect: onReconnect, compact: false)
                    Text("Window reset · reconnect for live")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text(account.status.description)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(hovering ? 0.30 : 0.20))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(.white.opacity(hovering ? 0.12 : 0.055), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .modifier(BrokenAccountHighlight(isBroken: broken, cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering = $0 }
        .onTapGesture { showingResetDetails.toggle() }
        .popover(isPresented: $showingResetDetails, arrowEdge: .bottom) {
            ResetDetailsPopover(
                account: account,
                blurEmails: blurEmails,
                canRemove: canRemove,
                onReconnect: {
                    showingResetDetails = false
                    onReconnect()
                },
                onRemove: {
                    showingResetDetails = false
                    onRemove()
                })
        }
        .contextMenu {
            if account.provider != .gemini {
                Button("Reconnect", action: onReconnect)
            }
            if canRemove {
                Divider()
                Button("Remove Account", role: .destructive, action: onRemove)
            }
        }
        .accessibilityAction(named: "Show reset times") {
            showingResetDetails = true
        }
        .help("Click for reset times · right-click to remove · data \(account.status.description)")
    }
}

private struct ResetDetailsPopover: View {
    let account: Account
    let blurEmails: Bool
    let canRemove: Bool
    let onReconnect: () -> Void
    let onRemove: () -> Void
    @State private var confirmingRemove = false

    var body: some View {
        let windows = AccountPresentation.detailWindows(for: account)

        VStack(alignment: .leading, spacing: 9) {
            EmailLabel(
                text: account.label,
                blurEmails: blurEmails,
                font: .system(size: 12, weight: .semibold))

            if windows.isEmpty {
                Text("Reset times are available after using this account")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(windows) { window in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(window.label)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .frame(width: 56, alignment: .leading)
                        Text("\(Int(window.remainingPercent.rounded()))% left")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .frame(width: 52, alignment: .trailing)
                        Text(AccountPresentation.resetDetail(for: window))
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 8) {
                Text("Data \(account.status.description)")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Spacer()
                if account.provider != .gemini {
                    Button("Reconnect", action: onReconnect)
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                if canRemove {
                    if confirmingRemove {
                        Button("Confirm Remove", role: .destructive, action: onRemove)
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.red)
                    } else {
                        Button("Remove") { confirmingRemove = true }
                            .buttonStyle(.plain)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.red.opacity(0.85))
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 318, alignment: .leading)
        .preferredColorScheme(.dark)
    }
}

private struct PlanBadge: View {
    let plan: String?
    var compact = false

    var body: some View {
        if let plan, !plan.isEmpty {
            Text(plan.uppercased())
                .font(.system(size: compact ? 7 : 8, weight: .bold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, compact ? 4 : 5)
                .padding(.vertical, 1)
                .background(.white.opacity(0.075))
                .clipShape(Capsule())
        }
    }
}

private struct RemainingBar: View {
    let remaining: Double
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.09))
                Capsule()
                    .fill(tint)
                    .frame(width: max(
                        remaining > 0 ? 2 : 0,
                        geometry.size.width * min(max(remaining, 0), 100) / 100))
            }
        }
        .frame(height: height)
        .accessibilityLabel("\(Int(remaining.rounded())) percent left")
    }

    private var tint: AnyShapeStyle {
        switch remaining {
        case ..<15:
            return AnyShapeStyle(LinearGradient(
                colors: [.red, Color(red: 1, green: 0.55, blue: 0.60)],
                startPoint: .leading, endPoint: .trailing))
        case ..<41:
            return AnyShapeStyle(LinearGradient(
                colors: [.orange, Color(red: 1, green: 0.78, blue: 0.42)],
                startPoint: .leading, endPoint: .trailing))
        default:
            return AnyShapeStyle(LinearGradient(
                colors: [Color(red: 0.36, green: 0.53, blue: 1),
                         Color(red: 0.88, green: 0.92, blue: 1)],
                startPoint: .leading, endPoint: .trailing))
        }
    }
}

private struct DashboardTransientStatus: View {
    @ObservedObject var manager: AccountManager
    @State private var loginCode = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if manager.pendingCodexLogin != nil {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for OpenAI Codex sign-in in your browser…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { manager.cancelCodexLogin() }
                        .buttonStyle(.plain)
                }
            }

            if let pending = manager.pendingClaudeLogin {
                if pending.usesCallback {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Anthropic sign-in in your browser…")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { manager.cancelClaudeLogin() }
                            .buttonStyle(.plain)
                    }
                } else {
                    Text("Sign-in link copied. If Chrome opened the wrong account, paste the link into the window signed into the right one. After Approve, copy the code shown and paste it here.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("Paste code") {
                            let code = (NSPasteboard.general.string(forType: .string) ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !code.isEmpty, !code.hasPrefix("http") else { return }
                            manager.completeClaudeLogin(pasted: code)
                        }
                        .help("Use the code you copied from the Anthropic page")
                        TextField("code#state", text: $loginCode)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 10, design: .monospaced))
                        Button("Add") {
                            let code = loginCode.trimmingCharacters(
                                in: .whitespacesAndNewlines)
                            guard !code.isEmpty else { return }
                            manager.completeClaudeLogin(pasted: code)
                            loginCode = ""
                        }
                        Button("Cancel") {
                            manager.cancelClaudeLogin()
                            loginCode = ""
                        }
                    }
                }
            }

            if let error = manager.lastError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
        .padding(.horizontal, 2)
    }
}
