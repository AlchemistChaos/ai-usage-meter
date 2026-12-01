import Foundation
import Darwin

/// Reads Gemini / Antigravity usage limits via the official `agy` CLI
/// (`agy -p /usage --output-format json`), which is a zero-token local command.
enum AntigravityProvider {
    static let accountCacheKey = "gemini:antigravity"
    static let defaultProfileName = "antigravity"
    static let usageArguments = ["-p", "/usage", "--output-format", "json"]

    enum ClientError: LocalizedError {
        case executableNotFound
        case invalidResponse
        case commandFailed(String)
        case timedOut
        case transport(String)

        var errorDescription: String? {
            switch self {
            case .executableNotFound:
                return "Antigravity CLI (agy) not found."
            case .invalidResponse:
                return "Antigravity returned an unreadable usage response."
            case .commandFailed(let message):
                return message.isEmpty
                    ? "Antigravity usage command failed."
                    : "Antigravity: \(message)"
            case .timedOut:
                return "Antigravity usage request timed out."
            case .transport(let message):
                return "Antigravity transport failed: \(message)"
            }
        }
    }

    static func executableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        var candidates: [String] = []
        if let override = environment["CCM_AGY_EXECUTABLE"], !override.isEmpty {
            candidates.append(override)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        candidates.append(contentsOf: [
            home.appending(path: ".local/bin/agy").path(),
            home.appending(path: ".gemini/antigravity-cli/bin/agy").path(),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ])
        if let path = environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map {
                "\($0)/agy"
            })
        }

        return candidates.lazy
            .map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path()) }
    }

    static func isInstalled() -> Bool {
        executableURL() != nil
    }

    // MARK: - JSON Decoding

    private struct CLIResponse: Decodable {
        let status: String?
        let response: String?
        let error: String?
        let command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let groups: [QuotaGroup]?
    }

    private struct QuotaGroup: Decodable {
        let name: String
        let buckets: [QuotaBucket]
    }

    private struct QuotaBucket: Decodable {
        let id: String
        let name: String
        let window: String
        let remainingFraction: Double
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id, name, window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }

    static func decodeUsageSnapshot(
        from data: Data,
        capturedAt: Date = Date()
    ) throws -> CodexProvider.Snapshot {
        // agy may occasionally emit non-JSON diagnostic lines before the JSON object;
        // extract the JSON payload cleanly when present.
        let jsonData = extractJSONPayload(from: data) ?? data
        let decoded: CLIResponse
        do {
            decoded = try JSONDecoder().decode(CLIResponse.self, from: jsonData)
        } catch {
            throw ClientError.invalidResponse
        }

        if let status = decoded.status, status.uppercased() != "SUCCESS" {
            let detail = decoded.error ?? decoded.response ?? status
            throw ClientError.commandFailed(detail)
        }

        guard let groups = decoded.command?.data?.groups, !groups.isEmpty else {
            throw ClientError.invalidResponse
        }

        var primaryWindows: [UsageWindow] = []
        var secondaryWindows: [UsageWindow] = []

        for group in groups {
            let isGeminiGroup = group.name.localizedCaseInsensitiveContains("gemini")
            for bucket in group.buckets {
                let minutes = windowMinutes(for: bucket.window, id: bucket.id)
                guard minutes > 0 else { continue }
                let remaining = min(max(bucket.remainingFraction, 0), 1)
                let usedPercent = min(max((1.0 - remaining) * 100.0, 0), 100)
                let resetsAt = parseResetDate(bucket.resetTime)
                let label = windowLabel(
                    groupName: group.name,
                    isGeminiGroup: isGeminiGroup,
                    window: bucket.window,
                    minutes: minutes)
                let item = UsageWindow(
                    label: label,
                    usedPercent: usedPercent,
                    windowMinutes: minutes,
                    resetsAt: resetsAt)
                if isGeminiGroup {
                    primaryWindows.append(item)
                } else {
                    secondaryWindows.append(item)
                }
            }
        }

        // Order Gemini windows first (5h, Weekly) so shortWindow/longWindow
        // and menu-bar selection always read the primary Gemini pool, followed
        // by shared 3rd-party model pools (e.g. Claude/GPT via Antigravity).
        primaryWindows.sort { $0.windowMinutes < $1.windowMinutes }
        secondaryWindows.sort { $0.windowMinutes < $1.windowMinutes }
        let windows = primaryWindows + secondaryWindows
        guard !windows.isEmpty else {
            throw ClientError.invalidResponse
        }

        return CodexProvider.Snapshot(
            windows: windows,
            plan: "agy",
            capturedAt: capturedAt)
    }

    private static func extractJSONPayload(from data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("{"), trimmed.hasSuffix("}") {
                return Data(trimmed.utf8)
            }
        }
        guard let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace < lastBrace
        else { return nil }
        return Data(text[firstBrace...lastBrace].utf8)
    }

    private static func windowMinutes(for window: String, id: String) -> Int {
        let lower = window.lowercased()
        let idLower = id.lowercased()
        if lower == "5h" || idLower.hasSuffix("-5h") { return 300 }
        if lower == "weekly" || lower == "7d" || idLower.hasSuffix("-weekly") { return 10_080 }
        if lower == "daily" || lower == "24h" || lower == "1d" { return 1_440 }
        if lower.hasSuffix("h"), let h = Int(lower.dropLast()), h > 0 { return h * 60 }
        if lower.hasSuffix("d"), let d = Int(lower.dropLast()), d > 0 { return d * 1_440 }
        if lower.hasSuffix("m"), let m = Int(lower.dropLast()), m > 0 { return m }
        return 0
    }

    private static func windowLabel(
        groupName: String,
        isGeminiGroup: Bool,
        window: String,
        minutes: Int
    ) -> String {
        if isGeminiGroup {
            switch minutes {
            case 300: return "5h"
            case 10_080: return "Weekly"
            case 1_440: return "Daily"
            default: return window
            }
        }
        let prefix = groupName.localizedCaseInsensitiveContains("claude")
            || groupName.localizedCaseInsensitiveContains("gpt")
            ? "3P"
            : String(groupName.prefix(4))
        switch minutes {
        case 300: return "\(prefix) 5h"
        case 10_080: return "\(prefix) wk"
        case 1_440: return "\(prefix) 1d"
        default: return "\(prefix) \(window)"
        }
    }

    private static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: raw) ?? plain.date(from: raw) else {
            return nil
        }
        // agy reports 1970-01-01T00:00:00Z for unused buckets with no active window.
        guard date.timeIntervalSince1970 > 86_400 else { return nil }
        return date
    }

    // MARK: - Live Process Runner

    static func fetchSnapshot(timeout: TimeInterval = 15) async throws -> CodexProvider.Snapshot {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(returning: try fetchSnapshotBlocking(timeout: timeout))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func fetchSnapshotBlocking(timeout: TimeInterval) throws -> CodexProvider.Snapshot {
        guard let executable = executableURL() else {
            throw ClientError.executableNotFound
        }

        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = executable
        process.arguments = usageArguments
        process.environment = processEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors

        let lock = NSLock()
        var stdoutData = Data()
        var stderrData = Data()

        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            if stdoutData.count < 256 * 1024 {
                stdoutData.append(chunk)
            }
            lock.unlock()
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            if stderrData.count < 16 * 1024 {
                stderrData.append(chunk)
            }
            lock.unlock()
        }

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        defer {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        try process.run()

        let waitResult = exitSemaphore.wait(timeout: .now() + max(1.0, timeout))
        if waitResult == .timedOut {
            process.terminate()
            throw ClientError.timedOut
        }

        // Drain any trailing buffered bytes after exit.
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        let remainingOut = output.fileHandleForReading.readDataToEndOfFile()
        let remainingErr = errors.fileHandleForReading.readDataToEndOfFile()

        lock.lock()
        stdoutData.append(remainingOut)
        stderrData.append(remainingErr)
        let finalOut = stdoutData
        let finalErr = stderrData
        lock.unlock()

        if process.terminationStatus != 0 && finalOut.isEmpty {
            let errText = String(data: finalErr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ClientError.commandFailed(String(errText.prefix(240)))
        }

        do {
            return try decodeUsageSnapshot(from: finalOut, capturedAt: Date())
        } catch {
            if process.terminationStatus != 0 {
                let errText = String(data: finalErr, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !errText.isEmpty {
                    throw ClientError.commandFailed(String(errText.prefix(240)))
                }
            }
            throw error
        }
    }

    static func processEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let home = FileManager.default.homeDirectoryForCurrentUser.path()
        let extraPaths = [
            "\(home)/.local/bin",
            "\(home)/.gemini/antigravity-cli/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ]
        let existing = env["PATH"] ?? ""
        let existingParts = Set(existing.split(separator: ":").map(String.init))
        let missing = extraPaths.filter { !existingParts.contains($0) }
        if existing.isEmpty {
            env["PATH"] = extraPaths.joined(separator: ":")
        } else if !missing.isEmpty {
            env["PATH"] = (missing + [existing]).joined(separator: ":")
        }
        if env["HOME"] == nil || env["HOME"]?.isEmpty == true {
            env["HOME"] = home
        }
        return env
    }
}
