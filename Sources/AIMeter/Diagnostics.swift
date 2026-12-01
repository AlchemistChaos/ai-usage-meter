import Foundation
import AppKit

/// Prints exactly what the app can and cannot read, so credential and usage
/// detection can be verified from the terminal.
enum Diagnostics {
    static func run() {
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            await runAsync()
            finished.signal()
        }
        finished.wait()
    }

    private static func runAsync() async {
        print("=== AI Meter diagnostics ===\n")

        print("[Codex] active credential: \(ProfileStore.activeCredentialPath(.codex).path())")
        let liveCredential = ProfileStore.activeCredentialPath(.codex)
        let cliIdentity = CodexProvider.identity(at: liveCredential)
        let cliCredentialModifiedAt = CodexProvider.modificationDate(at: liveCredential)
        if let id = cliIdentity {
            print("  email:      \(id.email ?? "—")")
            print("  plan:       \(id.plan ?? "—")")
            print("  account_id: \(id.accountID)")
        } else {
            print("  no readable Codex credential")
        }
        let desktopState = CodexProvider.desktopAccountState()
        let desktopIsRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: CodexProvider.desktopBundleIdentifier).isEmpty
        print("  desktop scope account_id: \(desktopState?.accountID ?? "none")")
        if let modifiedAt = desktopState?.modifiedAt {
            print("  desktop scope modified:   \(modifiedAt)")
        }
        print("  Codex desktop running:    \(desktopIsRunning)")

        print("\n[Codex] live app-server usage:")
        do {
            let snap = try await CodexRateLimitClient.fetchSnapshot()
            printSnapshot(snap)
        } catch {
            print("  unavailable: \(error.localizedDescription)")
        }

        print("\n[Codex] SQLite fallback usage from \(CodexProvider.logsDB.lastPathComponent):")
        if let snap = CodexProvider.latestSnapshot() {
            printSnapshot(snap)
        } else {
            print("  no rate-limit headers found in recent logs")
        }

        print("\n[Codex] saved profiles: \(ProfileStore.listProfiles(.codex))")
        let resolvedAccountID = CodexProvider.activeAccountIdentity(
            desktopAccountID: desktopState?.accountID,
            desktopModifiedAt: desktopState?.modifiedAt,
            desktopIsRunning: desktopIsRunning,
            cliAccountID: cliIdentity?.accountID,
            cliCredentialModifiedAt: cliCredentialModifiedAt)
        let resolvedProfile = resolvedAccountID.flatMap { accountID in
            ProfileStore.listProfiles(.codex).first { name in
                CodexProvider.accountIdentity(
                    at: ProfileStore.profileFile(.codex, name)) == accountID
            }
        }
        print("  resolved active account_id: \(resolvedAccountID ?? "none")")
        print("  resolved active profile: \(resolvedProfile ?? "none imported")")

        let probe = ClaudeProvider.probe()
        print("\n[Claude] oauth credential found: \(probe.foundOAuth)")
        print("  \(probe.detail)")
        if let id = ClaudeProvider.identity() {
            print("  email: \(id.email ?? "—")  plan: \(id.plan ?? "—")")
        }
        print("  profiles: \(ClaudeProvider.listProfiles())")
        for uuid in ClaudeProvider.listProfiles() {
            let stored = ClaudeProvider.storedProfile(uuid)
            let tok = ClaudeProvider.profileToken(uuid)
            let expText = tok?.expiresAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "unknown"
            let state = (tok?.isExpired ?? true) ? "expired (reconnect for Fable)" : "valid"
            print("  - \(stored.email ?? uuid): \(state), exp \(expText)")
            if let tok, !tok.isExpired {
                do {
                    let windows = try await ClaudeProvider.fetchUsage(token: tok.accessToken)
                    for w in windows {
                        print(String(
                            format: "      %-12@ %5.1f%% used, %d min, resets in %@",
                            w.label as NSString, w.usedPercent, w.windowMinutes,
                            w.resetsInDescription as NSString))
                    }
                } catch {
                    print("      live usage error: \(error.localizedDescription)")
                }
            }
        }

        print("\n[Gemini / Antigravity] agy CLI: \(AntigravityProvider.executableURL()?.path() ?? "not found")")
        if AntigravityProvider.isInstalled() {
            do {
                let snap = try await AntigravityProvider.fetchSnapshot()
                printSnapshot(snap)
            } catch {
                print("  unavailable: \(error.localizedDescription)")
            }
        }
    }

    private static func printSnapshot(_ snap: CodexProvider.Snapshot) {
        print("  captured: \(snap.capturedAt)")
        print("  plan:     \(snap.plan ?? "—")")
        for window in snap.windows {
            print(String(
                format: "  %-8@ %5.1f%% used, %d min window, resets in %@",
                window.label as NSString,
                window.usedPercent,
                window.windowMinutes,
                window.resetsInDescription as NSString))
        }
    }
}

extension Diagnostics {
    /// `--selftest <name>`: import the current login as a profile, switch to it,
    /// and verify the live credential survived intact.
    static func selfTest(name: String) {
        do {
            let live = ProfileStore.activeCredentialPath(.codex)
            let before = try Data(contentsOf: live)
            try ProfileStore.importActive(.codex, as: name)
            print("imported profile '\(name)'")
            print("detected active profile: \(ProfileStore.activeProfileName(.codex) ?? "none")")

            try ProfileStore.activate(.codex, name: name)
            let after = try Data(contentsOf: live)
            print("credential intact after switch: \(before == after)")

            let attrs = try FileManager.default.attributesOfItem(atPath: live.path())
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            print(String(format: "live credential permissions: %o", perms))

            let backups = ProfileStore.backupsRoot.appending(path: "codex")
            let n = (try? FileManager.default.contentsOfDirectory(atPath: backups.path()))?.count ?? 0
            print("backups on disk: \(n)")
        } catch {
            print("FAILED: \(error.localizedDescription)")
        }
    }
}
