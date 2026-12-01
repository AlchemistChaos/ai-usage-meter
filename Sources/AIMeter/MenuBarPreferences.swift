struct MenuBarSelection: Equatable {
    var showsClaudeFiveHour: Bool
    var showsClaudeWeekly: Bool
    var showsClaudeFable: Bool
    var showsCodexWeekly: Bool
    var showsGeminiFiveHour: Bool
    var showsGeminiWeekly: Bool

    init(
        showsClaudeFiveHour: Bool,
        showsClaudeWeekly: Bool,
        showsClaudeFable: Bool,
        showsCodexWeekly: Bool,
        showsGeminiFiveHour: Bool = false,
        showsGeminiWeekly: Bool = false
    ) {
        self.showsClaudeFiveHour = showsClaudeFiveHour
        self.showsClaudeWeekly = showsClaudeWeekly
        self.showsClaudeFable = showsClaudeFable
        self.showsCodexWeekly = showsCodexWeekly
        self.showsGeminiFiveHour = showsGeminiFiveHour
        self.showsGeminiWeekly = showsGeminiWeekly
    }

    static let standard = MenuBarSelection(
        showsClaudeFiveHour: true,
        showsClaudeWeekly: false,
        showsClaudeFable: false,
        showsCodexWeekly: true,
        showsGeminiFiveHour: true,
        showsGeminiWeekly: false)
}

enum MenuBarPreferenceKey {
    static let claudeFiveHour = "menuBar.showsClaudeFiveHour"
    static let claudeWeekly = "menuBar.showsClaudeWeekly"
    static let claudeFable = "menuBar.showsClaudeFable"
    static let codexWeekly = "menuBar.showsCodexWeekly"
    static let geminiFiveHour = "menuBar.showsGeminiFiveHour"
    static let geminiWeekly = "menuBar.showsGeminiWeekly"
}
