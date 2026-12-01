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

@main
enum AntigravityProviderHarness {
    static func main() {
        let sample = """
        {"conversation_id":"","status":"SUCCESS","response":"ok","duration_seconds":0,"num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.9654122591,"reset_time":"2026-12-06T02:29:40Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.927007556,"reset_time":"2026-11-30T03:54:19Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.75,"reset_time":"2026-11-30T06:00:00Z"}]}]}}}
        """
        let capturedAt = Date(timeIntervalSince1970: 1_796_006_000)
        let snapshot = try! AntigravityProvider.decodeUsageSnapshot(
            from: Data(sample.utf8),
            capturedAt: capturedAt)

        expect(snapshot.windows.map(\.label) == ["5h", "Weekly", "3P 5h", "3P wk"],
               "Gemini windows should be ordered before 3P windows")
        expect(abs((snapshot.windows[0].remainingPercent) - 92.7007556) < 0.01,
               "5h remaining percent should convert from remaining_fraction")
        expect(abs((snapshot.windows[1].remainingPercent) - 96.54122591) < 0.01,
               "Weekly remaining percent should convert from remaining_fraction")
        expect(snapshot.windows[0].resetsAt != nil && snapshot.windows[1].resetsAt != nil,
               "valid ISO reset times should parse into Dates")
        expect(snapshot.windows[2].remainingPercent == 75.0 && snapshot.windows[2].resetsAt != nil,
               "active 3P bucket should preserve remaining percent and reset time")
        expect(snapshot.windows[3].resetsAt == nil,
               "epoch-zero 1970-01-01T00:00:00Z reset_time should become nil")

        // Diagnostic prefix lines before JSON should be tolerated cleanly.
        let noisy = "I1130 starting cli\n" + sample + "\n"
        let noisySnapshot = try! AntigravityProvider.decodeUsageSnapshot(
            from: Data(noisy.utf8),
            capturedAt: capturedAt)
        expect(noisySnapshot.windows.count == 4,
               "leading CLI log lines should not break JSON extraction")

        // Non-SUCCESS status should throw commandFailed.
        let failed = #"{"status":"ERROR","error":"Not signed in"}"#
        do {
            _ = try AntigravityProvider.decodeUsageSnapshot(from: Data(failed.utf8))
            fputs("FAIL: error status should throw\n", stderr)
            exit(1)
        } catch {
            expect(error.localizedDescription.contains("Not signed in"),
                   "error status should preserve detail message")
        }

        print("PASS: Antigravity (agy) provider usage parsing")
    }
}
