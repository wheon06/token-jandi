import CryptoKit
import Foundation

/// Daily totals the app remembers, so usage stays visible after an agent deletes its
/// logs (Claude Code removes them after 30 days by default).
///
/// The logs stay the source of truth: a day whose log files all still exist always
/// shows what they say. Only the usage that disappeared together with a file is kept
/// here and added on top. Corrections to the counting therefore apply to every day that
/// can still be read, and a file that comes back is not counted twice.
nonisolated struct UsageHistory: Codable, Equatable {
    struct LogFile: Codable, Equatable {
        var source: UsageProvider
        /// Days the file holds usage for.
        var days: Set<String>
        var isMissing = false
    }

    struct Day: Codable, Equatable {
        /// What was last shown: usage in the logs plus `lost`.
        var usage: [UsageProvider: UsageTotals] = [:]
        /// Usage whose log file is gone.
        var lost: [UsageProvider: UsageTotals] = [:]
    }

    static let currentVersion = 1

    private(set) var version = Self.currentVersion
    /// Every log file seen so far, by `LogFileFingerprint.historyID`.
    private(set) var files: [String: LogFile] = [:]
    /// By `yyyy-MM-dd`.
    private(set) var days: [String: Day] = [:]

    /// Whether this Codex thread was counted from its log file at some point.
    func hasSeenCodexThread(_ threadID: String) -> Bool {
        files[LogFileFingerprint.codexHistoryID(threadID: threadID)] != nil
    }

    /// Records the current logs and returns their daily usage with the usage of deleted
    /// files added.
    mutating func update(
        with logged: [Date: DailyUsageData],
        files present: [String: LogFile],
        calendar: Calendar
    ) -> [Date: DailyUsageData] {
        let keys = DayKeys(calendar: calendar)
        var live: [String: [UsageProvider: UsageTotals]] = [:]
        for (date, usage) in logged {
            live[keys.key(for: date)] = usage.sourceBreakdown
        }

        // Files that disappeared or came back since the last update.
        var changedDays: [UsageProvider: Set<String>] = [:]
        for (id, file) in files where file.isMissing != (present[id] == nil) {
            changedDays[file.source, default: []].formUnion(file.days)
            files[id]?.isMissing.toggle()
        }
        files.merge(present) { $1 }

        var missingDays: [UsageProvider: Set<String>] = [:]
        for file in files.values where file.isMissing {
            missingDays[file.source, default: []].formUnion(file.days)
        }

        for (source, changed) in changedDays {
            for key in changed {
                var lost: UsageTotals?
                if missingDays[source]?.contains(key) == true, let shown = days[key]?.usage[source] {
                    lost = shown.subtracting(live[key]?[source] ?? UsageTotals())
                }
                days[key]?.lost[source] = lost?.hasUsage == true ? lost : nil
            }
        }

        var updated: [String: Day] = live.mapValues { Day(usage: $0) }
        for (key, day) in days where !day.lost.isEmpty {
            updated[key, default: Day()].lost = day.lost
            for (source, lost) in day.lost {
                updated[key]?.usage[source, default: UsageTotals()].add(lost)
            }
        }
        days = updated

        var result: [Date: DailyUsageData] = [:]
        for (key, day) in days {
            guard let date = keys.date(for: key) else { continue }
            var usage = DailyUsageData(date: date)
            for (source, totals) in day.usage {
                usage.add(totals, source: source)
            }
            result[date] = usage
        }
        return result
    }
}

/// Converts between the start of a day and `yyyy-MM-dd`, independent of the calendar
/// system the user has chosen.
nonisolated struct DayKeys {
    private let calendar: Calendar

    init(calendar: Calendar) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.calendar = gregorian
    }

    func key(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func date(for key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar
            .date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            .map(calendar.startOfDay(for:))
    }
}

/// The history on disk, in the app's own Application Support folder.
nonisolated struct UsageHistoryFile {
    let url: URL

    static var standard: UsageHistoryFile? {
        // The test host runs the whole app; it must not write into the real history.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .map { UsageHistoryFile(url: $0.appendingPathComponent("Token Jandi/usage-history.json")) }
    }

    /// `nil` when there is a history this version must not replace: it can't be read
    /// right now, or a newer version of the app wrote it.
    func load() -> UsageHistory? {
        guard FileManager.default.fileExists(atPath: url.path) else { return UsageHistory() }
        guard let data = try? Data(contentsOf: url) else { return nil }

        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > UsageHistory.currentVersion {
            return nil
        }
        if let history = try? decoder.decode(UsageHistory.self, from: data) {
            return history
        }

        // Damaged: start over, but keep the file for a manual rescue.
        let damagedURL = url.deletingPathExtension().appendingPathExtension("damaged.json")
        try? FileManager.default.removeItem(at: damagedURL)
        do {
            try FileManager.default.moveItem(at: url, to: damagedURL)
        } catch {
            return nil
        }
        return UsageHistory()
    }

    func save(_ history: UsageHistory) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(history).write(to: url, options: .atomic)
    }
}

nonisolated extension LogFileFingerprint {
    /// Identifies a session log in the history; `nil` for files without usage. Codex
    /// moves and compresses its logs, so those go by thread. Claude paths contain
    /// project names and are only stored as a hash.
    var historyID: String? {
        switch kind {
        case .claudeSession:
            return "claude:" + Self.shortHash(path)
        case .codexSession, .codexArchivedSession:
            let name = (path as NSString).lastPathComponent
            if let threadID = UsageLogParser.codexThreadID(fromFileName: name) {
                return Self.codexHistoryID(threadID: threadID)
            }
            return "codex:" + Self.shortHash(name.hasSuffix(".zst") ? String(name.dropLast(4)) : name)
        case .claudeStatusLine, .claudeAccount, .codexThreadDatabase:
            return nil
        }
    }

    static func codexHistoryID(threadID: String) -> String {
        "codex:" + threadID.lowercased()
    }

    private static func shortHash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
