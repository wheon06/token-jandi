import XCTest
import SQLite3
@testable import token_jandi

final class UsageLogParserTests: XCTestCase {
    private var root: URL!
    private let calendar = Calendar.current

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("token-jandi-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Claude Code

    func testClaudeLinesWithSameMessageAndRequestAreCountedOnce() throws {
        // Claude Code writes one line per content block; all repeat the same usage.
        try writeClaudeSession("session", lines: [
            claudeLine(id: "msg_1", requestID: "req_1", input: 10, output: 5, cacheRead: 100, cacheCreation: 20),
            claudeLine(id: "msg_1", requestID: "req_1", input: 10, output: 5, cacheRead: 100, cacheCreation: 20),
            claudeLine(id: "msg_1", requestID: "req_1", input: 10, output: 5, cacheRead: 100, cacheCreation: 20),
            claudeLine(id: "msg_2", requestID: "req_2", input: 1, output: 1, cacheRead: 0, cacheCreation: 0),
        ])

        let report = parser().parseUsageReport()
        let day = try XCTUnwrap(report.dailyUsage[dayOf("2026-10-20T07:00:00.000Z")])

        XCTAssertEqual(day.totals, UsageTotals(inputTokens: 11, outputTokens: 6, cacheReadTokens: 100, cacheCreationTokens: 20))
        XCTAssertEqual(day.sourceBreakdown[.claude]?.totalTokens, 137)
        XCTAssertNil(day.sourceBreakdown[.codex])
    }

    func testClaudeLinesWithoutMessageIDAreAllCounted() throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: nil, requestID: nil, input: 3, output: 0, cacheRead: 0, cacheCreation: 0),
            claudeLine(id: nil, requestID: nil, input: 3, output: 0, cacheRead: 0, cacheCreation: 0),
        ])

        let report = parser().parseUsageReport()
        XCTAssertEqual(report.dailyUsage.values.first?.totalTokens, 6)
    }

    func testClaudeSubagentLogsAreIncluded() throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        try writeFile(
            at: claudeProjectDir.appendingPathComponent("session/subagents/agent-1.jsonl"),
            lines: [claudeLine(id: "m2", requestID: "r2", input: 7, output: 0, cacheRead: 0, cacheCreation: 0)]
        )

        let parser = parser()
        XCTAssertEqual(parser.logFiles().count, 2)
        XCTAssertEqual(parser.parseUsageReport().dailyUsage.values.first?.totalTokens, 17)
    }

    /// Resuming or forking a session copies its earlier messages into the new file.
    func testClaudeMessagesCopiedIntoAnotherSessionAreCountedOnce() throws {
        let original = claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0)
        try writeClaudeSession("first", lines: [original])
        try writeClaudeSession("resumed", lines: [
            original,
            claudeLine(id: "m2", requestID: "r2", input: 7, output: 0, cacheRead: 0, cacheCreation: 0),
        ])

        XCTAssertEqual(parser().parseUsageReport().dailyUsage.values.first?.totalTokens, 17)
    }

    func testClaudeStreamingLineIsReplacedByTheFinalUsage() throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 1, cacheRead: 0, cacheCreation: 0,
                       timestamp: "2026-10-20T07:00:00.000Z"),
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 90, cacheRead: 0, cacheCreation: 0,
                       timestamp: "2026-10-20T07:00:05.000Z"),
        ])

        XCTAssertEqual(parser().parseUsageReport().dailyUsage.values.first?.totalTokens, 100)
    }

    func testNonAssistantAndUsageLessLinesAreIgnored() throws {
        try writeClaudeSession("session", lines: [
            #"{"type":"user","timestamp":"2026-10-20T07:00:00.000Z","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"assistant","timestamp":"2026-10-20T07:00:00.000Z","message":{"id":"m","role":"assistant"}}"#,
            "not json at all",
        ])

        XCTAssertTrue(parser().parseUsageReport().dailyUsage.isEmpty)
    }

    // MARK: - Codex

    func testCodexSumsPerRequestDeltasAndMapsCachedInput() throws {
        try writeCodexSession(lines: [
            codexTokenCount(at: "2026-10-20T07:00:44.995Z", lastInput: 41261, lastCached: 0, lastOutput: 149, total: 41410),
            codexTokenCount(at: "2026-10-20T07:00:57.813Z", lastInput: 49332, lastCached: 40960, lastOutput: 139, total: 90881),
        ])

        let report = parser().parseUsageReport()
        let day = try XCTUnwrap(report.dailyUsage[dayOf("2026-10-20T07:00:44.995Z")])
        let codex = try XCTUnwrap(day.sourceBreakdown[.codex])

        XCTAssertEqual(codex.totalTokens, 41410 + 49471)
        XCTAssertEqual(codex.cacheReadTokens, 40960)
        XCTAssertEqual(codex.inputTokens, 41261 + (49332 - 40960))
        XCTAssertEqual(codex.outputTokens, 149 + 139)
    }

    func testCodexRepeatedTokenCountWithIdenticalInfoIsSkipped() throws {
        let event = codexTokenCount(at: "2026-10-20T07:00:44.995Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110)
        try writeCodexSession(lines: [event, event])

        XCTAssertEqual(parser().parseUsageReport().dailyUsage.values.first?.totalTokens, 110)
    }

    func testCodexFallsBackToCumulativeDeltaWithoutLastTokenUsage() throws {
        try writeCodexSession(lines: [
            codexCumulativeOnly(at: "2026-10-20T07:00:00.000Z", total: 500),
            codexCumulativeOnly(at: "2026-10-20T07:01:00.000Z", total: 800),
        ])

        XCTAssertEqual(parser().parseUsageReport().dailyUsage.values.first?.totalTokens, 800)
    }

    func testCodexUsageRecordsReplaceTheTokenCountsThatFollowThem() throws {
        try writeCodexSession(lines: [
            // Written by an older Codex, before records existed.
            codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
            codexUsageRecord(at: "2026-10-20T07:01:00.000Z", responseID: "resp_1", input: 200, cached: 150, output: 20),
            codexTokenCount(at: "2026-10-20T07:01:00.001Z", lastInput: 200, lastCached: 150, lastOutput: 20, total: 330),
            // Some requests, such as a compaction, only have a record.
            codexUsageRecord(at: "2026-10-20T07:02:00.000Z", responseID: "resp_2", input: 300, cached: 0, output: 30),
        ])

        let day = try XCTUnwrap(parser().parseUsageReport().dailyUsage.values.first)
        XCTAssertEqual(day.totals, UsageTotals(inputTokens: 100 + 50 + 300, outputTokens: 60, cacheReadTokens: 150))
    }

    /// Subagent files start with a copy of the parent's events, stamped with the copy's time.
    func testCodexEventsCopiedIntoASubagentAreCountedOnceOnTheOriginalDay() throws {
        try writeCodexSession(name: "a-child", lines: [
            codexSessionMeta(id: "child", sessionID: "parent"),
            codexTokenCount(at: "2026-10-22T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
            codexTokenCount(at: "2026-10-22T07:00:09.000Z", lastInput: 5, lastCached: 0, lastOutput: 1, total: 116),
        ])
        try writeCodexSession(name: "b-parent", lines: [
            codexSessionMeta(id: "parent", sessionID: "parent"),
            codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
        ])

        let usage = parser().parseUsageReport().dailyUsage
        XCTAssertEqual(usage[try dayOf("2026-10-20T07:00:00.000Z")]?.totalTokens, 110)
        XCTAssertEqual(usage[try dayOf("2026-10-22T07:00:00.000Z")]?.totalTokens, 6)
    }

    func testCodexCopyOfAnEventCountedThroughItsRecordIsIgnored() throws {
        try writeCodexSession(name: "parent", lines: [
            codexSessionMeta(id: "parent", sessionID: "parent"),
            codexUsageRecord(at: "2026-10-20T07:00:00.000Z", responseID: "resp_1", input: 100, cached: 0, output: 10),
            codexTokenCount(at: "2026-10-20T07:00:00.001Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
        ])
        try writeCodexSession(name: "child", lines: [
            codexSessionMeta(id: "child", sessionID: "parent"),
            codexTokenCount(at: "2026-10-22T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
        ])

        let usage = parser().parseUsageReport().dailyUsage
        XCTAssertEqual(usage.values.map(\.totalTokens).reduce(0, +), 110)
        XCTAssertNil(usage[try dayOf("2026-10-22T07:00:00.000Z")])
    }

    func testUnrelatedCodexSessionsWithEqualNumbersAreBothCounted() throws {
        for id in ["one", "two"] {
            try writeCodexSession(name: id, lines: [
                codexSessionMeta(id: id, sessionID: id),
                codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
            ])
        }

        XCTAssertEqual(parser().parseUsageReport().dailyUsage.values.first?.totalTokens, 220)
    }

    func testCodexReportWithoutWindowsDoesNotHideTheLastLimits() throws {
        let empty = json([
            "timestamp": "2026-10-20T08:00:00.000Z",
            "type": "event_msg",
            "payload": ["type": "token_count", "info": NSNull(),
                        "rate_limits": ["limit_id": "premium", "primary": NSNull(), "secondary": NSNull()]],
        ])
        let limits = codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 1, lastCached: 0, lastOutput: 1, total: 2,
                                     primaryUsedPercent: 40)
        try writeCodexSession(name: "same-file", lines: [limits, empty])
        try writeCodexSession(name: "other-file", lines: [empty])

        XCTAssertEqual(parser().parseUsageReport().codexRateLimitStatus?.primary?.usedPercent, 40)
    }

    func testCodexKeepsTheLatestRateLimitStatus() throws {
        try writeCodexSession(name: "a", lines: [
            codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 1, lastCached: 0, lastOutput: 1, total: 2,
                            primaryUsedPercent: 10, windowMinutes: 10080),
        ])
        try writeCodexSession(name: "b", lines: [
            codexTokenCount(at: "2026-10-21T07:00:00.000Z", lastInput: 1, lastCached: 0, lastOutput: 1, total: 2,
                            primaryUsedPercent: 55, windowMinutes: 300),
        ])

        let status = try XCTUnwrap(parser().parseUsageReport().codexRateLimitStatus)
        XCTAssertEqual(status.primary?.usedPercent, 55)
        XCTAssertEqual(status.primary?.windowMinutes, 300)
        XCTAssertNil(status.secondary)
        XCTAssertEqual(status.planType, "team")
    }

    func testCodexWindowReportsResetOncePast() {
        let window = RateLimitWindow(usedPercent: 80, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1000))
        XCTAssertTrue(window.hasReset(at: Date(timeIntervalSince1970: 2000)))
        XCTAssertEqual(window.effectiveUsedPercent(at: Date(timeIntervalSince1970: 2000)), 0)
        XCTAssertEqual(window.effectiveUsedPercent(at: Date(timeIntervalSince1970: 500)), 80)
    }

    // MARK: - Store cache

    func testStoreReturnsNilWhenNothingChangedAndReparsesChangedFiles() async throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let store = UsageLogStore()

        let firstResult = await store.load(dataRootURL: root, force: false)
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.report.dailyUsage.values.first?.totalTokens, 10)
        XCTAssertTrue(first.hasAnyDataSource)

        let unchanged = await store.load(dataRootURL: root, force: false)
        XCTAssertNil(unchanged)

        let forcedResult = await store.load(dataRootURL: root, force: true)
        let forced = try XCTUnwrap(forcedResult)
        XCTAssertEqual(forced.report, first.report)

        // Appending changes size and mtime, so the file is parsed again.
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
            claudeLine(id: "m2", requestID: "r2", input: 5, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let updatedResult = await store.load(dataRootURL: root, force: false)
        let updated = try XCTUnwrap(updatedResult)
        XCTAssertEqual(updated.report.dailyUsage.values.first?.totalTokens, 15)
    }


    // MARK: - History of deleted logs

    private var historyFile: UsageHistoryFile {
        UsageHistoryFile(url: root.appendingPathComponent("app/usage-history.json"))
    }

    /// Loads with a new store, as after an app restart.
    private func loadAfterRestart() async throws -> UsageParseReport {
        let snapshot = await UsageLogStore(historyFile: historyFile).load(dataRootURL: root, force: true)
        return try XCTUnwrap(snapshot).report
    }

    private func deleteClaudeSession(_ name: String) throws {
        try FileManager.default.removeItem(at: claudeProjectDir.appendingPathComponent("\(name).jsonl"))
    }

    func testUsageOfDeletedLogsIsKeptAcrossRestarts() async throws {
        try writeClaudeSession("old", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 1, cacheRead: 100, cacheCreation: 20),
        ])
        try writeClaudeSession("other", lines: [
            claudeLine(id: "m2", requestID: "r2", input: 5, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let before = try await loadAfterRestart()

        try deleteClaudeSession("old")
        let after = try await loadAfterRestart()
        XCTAssertEqual(after, before)
        let again = try await loadAfterRestart()
        XCTAssertEqual(again, before)

        // Usage added to the same day later still counts on top.
        try writeClaudeSession("other", lines: [
            claudeLine(id: "m2", requestID: "r2", input: 5, output: 0, cacheRead: 0, cacheCreation: 0),
            claudeLine(id: "m3", requestID: "r3", input: 7, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let grown = try await loadAfterRestart()
        XCTAssertEqual(grown.dailyUsage.values.map(\.totalTokens), [131 + 5 + 7])

        try deleteClaudeSession("other")
        let allGone = try await loadAfterRestart()
        XCTAssertEqual(allGone, grown)
    }

    func testDeletionIsNoticedWhileTheAppRuns() async throws {
        try writeClaudeSession("old", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let store = UsageLogStore(historyFile: historyFile)
        _ = await store.load(dataRootURL: root, force: false)
        try deleteClaudeSession("old")
        let snapshot = await store.load(dataRootURL: root, force: false)
        XCTAssertEqual(snapshot?.report.dailyUsage.values.map(\.totalTokens), [10])
    }

    func testRestoredLogIsNotCountedTwice() async throws {
        let lines = [claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0)]
        try writeClaudeSession("old", lines: lines)
        try writeClaudeSession("other", lines: [
            claudeLine(id: "m2", requestID: "r2", input: 5, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let before = try await loadAfterRestart()
        try deleteClaudeSession("old")
        try deleteClaudeSession("other")
        _ = try await loadAfterRestart()

        try writeClaudeSession("old", lines: lines)
        let partlyRestored = try await loadAfterRestart()
        XCTAssertEqual(partlyRestored, before)
    }

    func testCopyInAnotherSessionIsNotAddedToTheDeletedOriginal() async throws {
        let original = claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0)
        try writeClaudeSession("first", lines: [original])
        try writeClaudeSession("resumed", lines: [original])
        let before = try await loadAfterRestart()
        try deleteClaudeSession("first")
        let after = try await loadAfterRestart()
        XCTAssertEqual(after, before)
    }

    /// While every log of a day exists, the logs decide, even when the result is lower.
    func testExistingLogsOverruleTheHistory() async throws {
        let line = claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0)
        let second = claudeLine(id: "m2", requestID: "r2", input: 10, output: 0, cacheRead: 0, cacheCreation: 0)
        try writeClaudeSession("session", lines: [line, second])
        _ = try await loadAfterRestart()
        try writeClaudeSession("session", lines: [line])
        let after = try await loadAfterRestart()
        XCTAssertEqual(after.dailyUsage.values.map(\.totalTokens), [10])
    }

    func testLogThatCannotBeReadAnymoreCountsAsDeleted() async throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        let before = try await loadAfterRestart()
        let path = claudeProjectDir.appendingPathComponent("session.jsonl").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let after = try await loadAfterRestart()
        XCTAssertEqual(after, before)
    }

    /// The thread database still lists a deleted thread; its usage is already known.
    func testDeletedCodexThreadIsNotEstimatedAgainFromTheDatabase() async throws {
        let threadID = "aaaaaaaa-0000-0000-0000-000000000001"
        let name = "rollout-2026-10-20T07-00-00-\(threadID)"
        try writeCodexSession(name: name, lines: [
            codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
        ])
        let createdAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-18T05:00:00Z"))
        try writeThreadDatabase(version: 5, rows: [(id: threadID, tokens: 110, createdAt: createdAt, archived: 0)])
        let before = try await loadAfterRestart()

        let sessions = root.appendingPathComponent(".codex/sessions/2026/10/20")
        try FileManager.default.removeItem(at: sessions.appendingPathComponent("\(name).jsonl"))
        let after = try await loadAfterRestart()
        XCTAssertNil(after.codexDatabaseFallback)
        XCTAssertEqual(after.dailyUsage, before.dailyUsage)
    }

    func testInaccessibleFolderLeavesTheHistoryAlone() async throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        _ = try await loadAfterRestart()
        let saved = try Data(contentsOf: historyFile.url)

        let empty = root.appendingPathComponent("empty/home", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let snapshot = await UsageLogStore(historyFile: historyFile).load(dataRootURL: empty, force: true)
        XCTAssertEqual(snapshot?.report.dailyUsage, [:])
        XCTAssertEqual(try Data(contentsOf: historyFile.url), saved)
    }

    func testHistoryFileHoldsNoPathsAndSurvivesDamageAndNewerVersions() async throws {
        try writeClaudeSession("session", lines: [
            claudeLine(id: "m1", requestID: "r1", input: 10, output: 0, cacheRead: 0, cacheCreation: 0),
        ])
        _ = try await loadAfterRestart()
        let saved = try String(contentsOf: historyFile.url, encoding: .utf8)
        XCTAssertFalse(saved.contains("project"))

        let newer = #"{"version":99,"something":"else"}"#
        try newer.write(to: historyFile.url, atomically: true, encoding: .utf8)
        let withNewer = try await loadAfterRestart()
        XCTAssertEqual(withNewer.dailyUsage.values.map(\.totalTokens), [10])
        XCTAssertEqual(try String(contentsOf: historyFile.url, encoding: .utf8), newer)

        try "{broken".write(to: historyFile.url, atomically: true, encoding: .utf8)
        _ = try await loadAfterRestart()
        XCTAssertEqual(try String(contentsOf: historyFile.url, encoding: .utf8), saved)
        let damaged = root.appendingPathComponent("app/usage-history.damaged.json")
        XCTAssertEqual(try String(contentsOf: damaged, encoding: .utf8), "{broken")
    }

    func testDayKeysIgnoreTheUsersCalendarSystem() throws {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        let day = try dayOf("2026-10-20T07:00:00.000Z")
        let key = DayKeys(calendar: buddhist).key(for: day)
        XCTAssertTrue(key.hasPrefix("2026-10-"))
        XCTAssertEqual(DayKeys(calendar: calendar).date(for: key), day)
    }

    // MARK: - Codex archived sessions (.jsonl.zst)

    func testArchivedCompressedCodexSessionIsParsed() throws {
        let lines = [
            codexTokenCount(at: "2026-03-01T07:00:00.000Z", lastInput: 1000, lastCached: 0, lastOutput: 50, total: 1050),
            codexTokenCount(at: "2026-03-01T08:00:00.000Z", lastInput: 2000, lastCached: 500, lastOutput: 70, total: 3120),
        ]
        let plain = Data((lines.joined(separator: "\n") + "\n").utf8)
        let compressed = try ZstdDecompressor.compress(plain)
        try writeData(compressed, at: archivedDir.appendingPathComponent(
            "rollout-2026-03-01T07-00-00-11111111-2222-3333-4444-555555555555.jsonl.zst"))

        let parser = parser()
        let files = parser.logFiles()
        XCTAssertEqual(files.map(\.kind), [.codexArchivedSession])

        let day = try XCTUnwrap(parser.parseUsageReport().dailyUsage[dayOf("2026-03-01T07:00:00.000Z")])
        XCTAssertEqual(day.sourceBreakdown[.codex]?.totalTokens, 1050 + 2070)
        XCTAssertEqual(day.sourceBreakdown[.codex]?.cacheReadTokens, 500)
    }

    /// Codex also compresses rollouts in place under `sessions/`. Those must be
    /// decoded exactly instead of falling back to the thread database estimate.
    func testCompressedCodexSessionLeftInSessionsFolderIsParsed() throws {
        let threadID = "11111111-2222-3333-4444-555555555555"
        let lines = [
            codexTokenCount(at: "2026-03-01T07:00:00.000Z", lastInput: 1000, lastCached: 0, lastOutput: 50, total: 1050),
        ]
        let compressed = try ZstdDecompressor.compress(Data((lines.joined(separator: "\n") + "\n").utf8))
        try writeData(compressed, at: root.appendingPathComponent(
            ".codex/sessions/2026/03/01/rollout-2026-03-01T07-00-00-\(threadID).jsonl.zst"))

        let createdAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-02-01T05:00:00Z"))
        try writeThreadDatabase(version: 5, rows: [
            (id: threadID, tokens: 999_999, createdAt: createdAt, archived: 0),
        ])

        let parser = parser()
        XCTAssertEqual(parser.logFiles().filter { $0.kind == .codexSession }.count, 1)

        let report = parser.parseUsageReport()
        XCTAssertNil(report.codexDatabaseFallback)
        XCTAssertNil(report.dailyUsage[calendar.startOfDay(for: createdAt)])

        let day = try XCTUnwrap(report.dailyUsage[dayOf("2026-03-01T07:00:00.000Z")])
        XCTAssertEqual(day.sourceBreakdown[.codex]?.totalTokens, 1050)
    }

    func testJSONLineReaderHandlesLinesSplitAcrossChunks() {
        let text = "{\"a\":1}\n{\"b\":2}\n{\"c\":3}"
        let data = Data(text.utf8)
        var reader = JSONLineReader()
        var seen: [[String: Any]] = []

        // Feed byte by byte so every line crosses a chunk boundary.
        for byte in data {
            reader.feed(Data([byte])) { seen.append($0) }
        }
        reader.finish { seen.append($0) }

        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen.last?["c"] as? Int, 3)
    }

    func testCodexThreadIDIsExtractedFromRolloutFileNames() {
        XCTAssertEqual(
            UsageLogParser.codexThreadID(fromFileName: "rollout-2026-10-20T15-59-28-01A1581B-A281-71F0-939E-7F755D45A6E9.jsonl"),
            "01a1581b-a281-71f0-939e-7f755d45a6e9"
        )
        XCTAssertEqual(
            UsageLogParser.codexThreadID(fromFileName: "rollout-2026-09-16T13-09-43-01a0a868-010d-74d2-b118-b27a8dd10cbd.jsonl.zst"),
            "01a0a868-010d-74d2-b118-b27a8dd10cbd"
        )
        XCTAssertNil(UsageLogParser.codexThreadID(fromFileName: "notes.txt"))
        XCTAssertNil(UsageLogParser.codexThreadID(fromFileName: "short.jsonl"))
    }

    // MARK: - Codex thread database fallback

    func testThreadDatabaseFillsInThreadsWithoutLogFiles() throws {
        let coveredID = "aaaaaaaa-0000-0000-0000-000000000001"
        let missingID = "bbbbbbbb-0000-0000-0000-000000000002"

        try writeCodexSession(name: "rollout-2026-10-20T07-00-00-\(coveredID)", lines: [
            codexTokenCount(at: "2026-10-20T07:00:00.000Z", lastInput: 100, lastCached: 0, lastOutput: 10, total: 110),
        ])
        let createdAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-01T05:00:00Z"))
        try writeThreadDatabase(version: 5, rows: [
            (id: coveredID, tokens: 999_999, createdAt: createdAt, archived: 0),
            (id: missingID, tokens: 4_321, createdAt: createdAt, archived: 1),
            (id: "cccccccc-0000-0000-0000-000000000003", tokens: 0, createdAt: createdAt, archived: 0),
        ])

        let parser = parser()
        XCTAssertEqual(parser.logFiles().filter { $0.kind == .codexThreadDatabase }.count, 1)

        let report = parser.parseUsageReport()
        XCTAssertEqual(report.codexDatabaseFallback, CodexDatabaseFallback(threadCount: 1, tokens: 4_321))

        let liveDay = try XCTUnwrap(report.dailyUsage[dayOf("2026-10-20T07:00:00.000Z")])
        XCTAssertEqual(liveDay.totalTokens, 110, "threads that still have a log file must not be double counted")

        let fallbackDay = try XCTUnwrap(report.dailyUsage[calendar.startOfDay(for: createdAt)])
        XCTAssertEqual(fallbackDay.sourceBreakdown[.codex]?.totalTokens, 4_321)
    }

    func testThreadDatabaseURLPicksTheNewestVersion() throws {
        try writeThreadDatabase(version: 3, rows: [])
        try writeThreadDatabase(version: 12, rows: [])
        XCTAssertEqual(parser().codexThreadDatabaseURL?.lastPathComponent, "state_12.sqlite")
    }

    func testStoreUsesDatabaseFallbackAndRefreshesWhenDatabaseChanges() async throws {
        let createdAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-07-01T05:00:00Z"))
        try writeThreadDatabase(version: 5, rows: [
            (id: "dddddddd-0000-0000-0000-000000000004", tokens: 500, createdAt: createdAt, archived: 1),
        ])
        let store = UsageLogStore()

        let firstResult = await store.load(dataRootURL: root, force: false)
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.report.codexDatabaseFallback?.tokens, 500)

        try writeThreadDatabase(version: 5, rows: [
            (id: "dddddddd-0000-0000-0000-000000000004", tokens: 500, createdAt: createdAt, archived: 1),
            (id: "eeeeeeee-0000-0000-0000-000000000005", tokens: 700, createdAt: createdAt, archived: 1),
        ])
        let secondResult = await store.load(dataRootURL: root, force: false)
        let second = try XCTUnwrap(secondResult)
        XCTAssertEqual(second.report.codexDatabaseFallback, CodexDatabaseFallback(threadCount: 2, tokens: 1_200))
    }


    // MARK: - Claude status line bridge

    private let statusLineJSON = """
    {"model":{"id":"claude-opus-5-5","display_name":"Opus"},
     "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},
                    "seven_day":{"used_percentage":41,"resets_at":1738857600},
                    "spend_limit":{"used_percentage":62.8,"resets_at":1740787200,"used_usd":314.12,"limit_usd":500,"period":"monthly"}}}
    """

    func testStatusLineBridgeParsesClaudeRateLimits() throws {
        let captured = Date(timeIntervalSince1970: 1_738_400_000)
        let status = try XCTUnwrap(ClaudeStatusLineBridge.parse(Data(statusLineJSON.utf8), capturedAt: captured))

        XCTAssertEqual(status.capturedAt, captured)
        XCTAssertEqual(status.fiveHour, RateLimitWindow(usedPercent: 23.5, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_738_425_600)))
        XCTAssertEqual(status.sevenDay?.windowMinutes, 10_080)
        XCTAssertEqual(status.sevenDay?.usedPercent, 41)
        XCTAssertEqual(status.spendLimit?.usedUSD, 314.12)
        XCTAssertEqual(status.spendLimit?.limitUSD, 500)
        XCTAssertEqual(status.spendLimit?.period, "monthly")
    }

    func testStatusLineWithoutRateLimitsIsIgnored() {
        let json = #"{"model":{"id":"claude-opus-5-5"},"context_window":{"used_percentage":12}}"#
        XCTAssertNil(ClaudeStatusLineBridge.parse(Data(json.utf8), capturedAt: Date()))
        XCTAssertNil(ClaudeStatusLineBridge.parse(Data("not json".utf8), capturedAt: Date()))
    }

    func testParserPicksUpTheStatusLineFileWithItsModificationTime() throws {
        let url = root.appendingPathComponent(".claude/token-jandi/statusline.json")
        try writeData(Data(statusLineJSON.utf8), at: url)
        let modified = try XCTUnwrap(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)

        let parser = parser()
        XCTAssertEqual(parser.logFiles().map(\.kind), [.claudeStatusLine])

        let status = try XCTUnwrap(parser.parseUsageReport().claudeRateLimitStatus)
        XCTAssertEqual(status.capturedAt.timeIntervalSince1970, modified.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(status.fiveHour?.usedPercent, 23.5)
        XCTAssertTrue(parser.parseUsageReport().dailyUsage.isEmpty, "the bridge file carries no token usage")
    }

    func testInstallerWritesScriptAndRewritesSettingsKeepingThePreviousStatusLine() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        let marker = root.appendingPathComponent("original-ran.txt")
        let original = """
        {"model":"opus","permissions":{"allow":["Bash(ls)"]},
         "statusLine":{"type":"command","command":"cat > '\(marker.path)'","padding":1}}
        """
        try original.write(to: settingsURL, atomically: true, encoding: .utf8)

        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)
        XCTAssertTrue(installer.isClaudeCodePresent)
        XCTAssertFalse(installer.isInstalled)

        try installer.install()
        XCTAssertTrue(installer.isInstalled)

        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
        XCTAssertEqual(settings["model"] as? String, "opus", "unrelated settings survive")
        XCTAssertEqual((settings["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash(ls)"])
        let statusLine = try XCTUnwrap(settings["statusLine"] as? [String: Any])
        XCTAssertEqual(statusLine["type"] as? String, "command")
        XCTAssertEqual(statusLine["command"] as? String, installer.scriptURL.path)
        XCTAssertEqual(statusLine["padding"] as? Int, 1, "other statusLine keys are kept")

        let attributes = try FileManager.default.attributesOfItem(atPath: installer.scriptURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? Int).map { $0 & 0o111 }, 0o111, "script is executable")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: installer.bridgeDirectoryURL.path)
            .filter { $0.hasPrefix("settings.json.backup-") }.isEmpty, "settings.json is backed up")

        // Run the installed script like Claude Code would and check both outputs.
        try run(script: installer.scriptURL, stdin: statusLineJSON)
        let status = try XCTUnwrap(parser().parseUsageReport().claudeRateLimitStatus)
        XCTAssertEqual(status.fiveHour?.usedPercent, 23.5)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), statusLineJSON, "previous status line still receives the JSON")

        // Installing again must not clobber the saved original with our own command.
        try installer.install()
        XCTAssertTrue(try String(contentsOf: installer.originalCommandURL, encoding: .utf8).contains(marker.path))

        try installer.uninstall()
        XCTAssertFalse(installer.isInstalled)
        let restored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
        XCTAssertEqual((restored["statusLine"] as? [String: Any])?["command"] as? String, "cat > '\(marker.path)'")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.originalCommandURL.path))
    }

    func testInstallerWorksWithoutExistingSettingsAndUninstallRemovesTheKey() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)

        try installer.install()
        XCTAssertTrue(installer.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.originalCommandURL.path))

        try run(script: installer.scriptURL, stdin: statusLineJSON)
        XCTAssertNotNil(parser().parseUsageReport().claudeRateLimitStatus)

        try installer.uninstall()
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
        XCTAssertNil(settings["statusLine"])
    }

    func testBridgeScriptKeepsTheLastLimitsWhenTheStatusLineHasNone() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)
        try installer.install()

        try run(script: installer.scriptURL, stdin: statusLineJSON)
        try run(script: installer.scriptURL, stdin: #"{"model":{"id":"x"},"context_window":{"used_percentage":null}}"#)

        XCTAssertEqual(parser().parseUsageReport().claudeRateLimitStatus?.fiveHour?.usedPercent, 23.5)
    }

    func testOutdatedBridgeScriptIsReplacedOnlyWhileTheBridgeIsOn() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)

        try installer.updateScriptIfNeeded()
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.scriptURL.path))

        try installer.install()
        let current = try String(contentsOf: installer.scriptURL, encoding: .utf8)
        let settings = try Data(contentsOf: installer.settingsURL)
        try "#!/bin/sh\n# old\n".write(to: installer.scriptURL, atomically: true, encoding: .utf8)

        try installer.updateScriptIfNeeded()
        XCTAssertEqual(try String(contentsOf: installer.scriptURL, encoding: .utf8), current)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installer.scriptURL.path))
        XCTAssertEqual(try Data(contentsOf: installer.settingsURL), settings, "settings.json is left alone")
    }

    func testInstallerRefusesToTouchUnparseableSettings() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try "{ not json".write(to: settingsURL, atomically: true, encoding: .utf8)
        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)

        XCTAssertThrowsError(try installer.install()) { error in
            XCTAssertEqual(error as? ClaudeBridgeInstaller.InstallError, .settingsUnreadable)
        }
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), "{ not json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.scriptURL.path))
    }

    func testInstallerReportsPermissionProblems() throws {
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: claudeDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claudeDir.path) }

        let installer = ClaudeBridgeInstaller(claudeDirURL: claudeDir)
        XCTAssertThrowsError(try installer.install()) { error in
            XCTAssertEqual(error as? ClaudeBridgeInstaller.InstallError, .permissionDenied)
        }
    }

    private func run(script: URL, stdin input: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        pipe.fileHandleForWriting.write(Data(input.utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    // MARK: - Formatting

    // MARK: - Plans

    func testClaudePlanNameIsBuiltFromOrganizationTypeAndRateLimitTier() {
        func name(_ organizationType: String?, _ tier: String?) -> String? {
            ClaudeAccountPlan(organizationType: organizationType, rateLimitTier: tier).displayName
        }
        XCTAssertEqual(name("claude_max", "default_claude_max_5x"), "Max 5x")
        XCTAssertEqual(name("claude_max", "default_claude_max_20x"), "Max 20x")
        XCTAssertEqual(name("claude_pro", "default_claude_ai"), "Pro")
        XCTAssertEqual(name("claude_team", "default_claude_max_5x"), "Team · Max 5x")
        XCTAssertEqual(name("claude_enterprise", nil), "Enterprise")
        XCTAssertNil(name(nil, nil))
        XCTAssertNil(name("something else", "default"), "unrecognized identifiers are not shown")
    }

    func testOnlyTeamAndEnterprisePlansAreReportedAsLackingLimits() {
        func name(_ organizationType: String?) -> String? {
            ClaudeAccountPlan(organizationType: organizationType, rateLimitTier: "default_claude_max_5x").planWithoutLimits
        }
        XCTAssertEqual(name("claude_team"), "Team")
        XCTAssertEqual(name("claude_enterprise"), "Enterprise")
        XCTAssertNil(name("claude_max"))
        XCTAssertNil(name("claude_pro"))
        XCTAssertNil(name(nil))
    }

    func testClaudePlanIsReadFromTheAccountFileNextToTheClaudeFolder() throws {
        try writeClaudeSession("session", lines: [claudeLine(id: "m1", requestID: "r1", input: 10, output: 5, cacheRead: 0, cacheCreation: 0)])
        let account: [String: Any] = [
            "oauthAccount": [
                "emailAddress": "someone@example.com",
                "organizationType": "claude_max",
                "userRateLimitTier": "default_claude_max_20x",
            ],
            "numStartups": 12,
        ]
        try writeData(
            try JSONSerialization.data(withJSONObject: account),
            at: root.appendingPathComponent(".claude.json")
        )

        let report = parser().parseUsageReport()
        XCTAssertEqual(report.claudePlan?.displayName, "Max 20x")
    }

    func testAccountFileWithoutPlanFieldsIsIgnored() throws {
        XCTAssertNil(ClaudeAccountPlan.parse(Data(#"{"oauthAccount": {"emailAddress": "someone@example.com"}}"#.utf8)))
        XCTAssertNil(ClaudeAccountPlan.parse(Data(#"{"numStartups": 3}"#.utf8)))
        XCTAssertNil(ClaudeAccountPlan.parse(Data("not json".utf8)))
    }

    func testCodexPlanNameComesFromThePlanType() {
        XCTAssertEqual(planDisplayWord("team"), "Team")
        XCTAssertEqual(planDisplayWord("plus"), "Plus")
        XCTAssertEqual(planDisplayWord("business_plus"), "Business Plus")
        XCTAssertNil(planDisplayWord(""))
        XCTAssertNil(planDisplayWord("<script>"))
    }

    // MARK: - Formatting

    func testFormatTokenCount() {
        XCTAssertEqual(formatTokenCount(0), "0")
        XCTAssertEqual(formatTokenCount(999), "999")
        XCTAssertEqual(formatTokenCount(1_500), "1.5K")
        XCTAssertEqual(formatTokenCount(2_340_000), "2.3M")
        XCTAssertEqual(formatTokenCount(3_432_600_000), "3.43B")
        XCTAssertEqual(formatTokenCount(999_949), "999.9K")
        XCTAssertEqual(formatTokenCount(999_950), "1.0M", "never 1000.0K")
        XCTAssertEqual(formatTokenCount(999_950_000), "1.00B", "never 1000.0M")
    }

    func testUsageLevels() {
        func level(_ tokens: Int) -> Int {
            TokenUsage(date: Date(), totals: UsageTotals(inputTokens: tokens), sourceBreakdown: [:]).level
        }
        XCTAssertEqual(level(0), 0)
        XCTAssertEqual(level(1), 1)
        XCTAssertEqual(level(1_000_000), 1)
        XCTAssertEqual(level(1_000_001), 2)
        XCTAssertEqual(level(10_000_001), 3)
        XCTAssertEqual(level(30_000_001), 4)
    }

    // MARK: - Helpers

    private func parser() -> UsageLogParser {
        UsageLogParser(dataRootURL: root, calendar: calendar)
    }

    private var claudeProjectDir: URL {
        root.appendingPathComponent(".claude/projects/-Users-me-project", isDirectory: true)
    }

    private func dayOf(_ iso: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return calendar.startOfDay(for: try XCTUnwrap(formatter.date(from: iso)))
    }

    private func writeFile(at url: URL, lines: [String]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeClaudeSession(_ name: String, lines: [String]) throws {
        try writeFile(at: claudeProjectDir.appendingPathComponent("\(name).jsonl"), lines: lines)
    }

    private func writeCodexSession(name: String = "rollout", lines: [String]) throws {
        try writeFile(
            at: root.appendingPathComponent(".codex/sessions/2026/10/20/\(name).jsonl"),
            lines: lines
        )
    }

    private func claudeLine(
        id: String?, requestID: String?, input: Int, output: Int, cacheRead: Int, cacheCreation: Int,
        timestamp: String = "2026-10-20T07:00:00.000Z"
    ) -> String {
        var message: [String: Any] = [
            "role": "assistant",
            "model": "claude-opus-5-5",
            "usage": [
                "input_tokens": input,
                "output_tokens": output,
                "cache_read_input_tokens": cacheRead,
                "cache_creation_input_tokens": cacheCreation,
            ],
        ]
        if let id { message["id"] = id }

        var line: [String: Any] = ["type": "assistant", "timestamp": timestamp, "message": message]
        if let requestID { line["requestId"] = requestID }
        return json(line)
    }

    private func codexTokenCount(
        at timestamp: String, lastInput: Int, lastCached: Int, lastOutput: Int, total: Int,
        primaryUsedPercent: Double = 0, windowMinutes: Int = 10080
    ) -> String {
        json([
            "timestamp": timestamp,
            "type": "event_msg",
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": ["total_tokens": total],
                    "last_token_usage": [
                        "input_tokens": lastInput,
                        "cached_input_tokens": lastCached,
                        "output_tokens": lastOutput,
                        "total_tokens": lastInput + lastOutput,
                    ],
                ],
                "rate_limits": [
                    "plan_type": "team",
                    "primary": [
                        "used_percent": primaryUsedPercent,
                        "window_minutes": windowMinutes,
                        "resets_at": 1_793_084_434,
                    ],
                    "secondary": NSNull(),
                ],
            ],
        ])
    }

    private func codexSessionMeta(id: String, sessionID: String) -> String {
        json([
            "timestamp": "2026-10-20T06:59:59.000Z",
            "type": "session_meta",
            "payload": ["id": id, "session_id": sessionID],
        ])
    }

    private func codexUsageRecord(at timestamp: String, responseID: String, input: Int, cached: Int, output: Int) -> String {
        json([
            "timestamp": timestamp,
            "type": "token_usage_record",
            "payload": [
                "response_id": responseID,
                "usage": [
                    "input_tokens": input,
                    "cached_input_tokens": cached,
                    "output_tokens": output,
                    "total_tokens": input + output,
                ],
            ],
        ])
    }

    private func codexCumulativeOnly(at timestamp: String, total: Int) -> String {
        json([
            "timestamp": timestamp,
            "type": "event_msg",
            "payload": [
                "type": "token_count",
                "info": ["total_token_usage": ["total_tokens": total]],
            ],
        ])
    }

    private var archivedDir: URL {
        root.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
    }

    private func writeData(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    /// Creates a minimal copy of Codex's `threads` table.
    private func writeThreadDatabase(
        version: Int,
        rows: [(id: String, tokens: Int, createdAt: Date, archived: Int)]
    ) throws {
        let dir = root.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("state_\(version).sqlite")
        try? FileManager.default.removeItem(at: url)

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        guard let db = handle else { return }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY, rollout_path TEXT NOT NULL, created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL, tokens_used INTEGER NOT NULL DEFAULT 0,
            archived INTEGER NOT NULL DEFAULT 0, model TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        for row in rows {
            let created = Int(row.createdAt.timeIntervalSince1970)
            let sql = """
            INSERT INTO threads (id, rollout_path, created_at, updated_at, tokens_used, archived)
            VALUES ('\(row.id)', '/missing/rollout-\(row.id).jsonl', \(created), \(created + 60), \(row.tokens), \(row.archived));
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
    }

    private func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}
