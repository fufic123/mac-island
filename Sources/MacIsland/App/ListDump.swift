import Foundation
import IslandCore

/// `MacIsland --dump-lists <file>`: reads this Mac's sessions, jobs, runs, Cowork sessions and
/// chats the way the running island does (its saved sessions plus a fresh scan), writes every row
/// of every page to the file, and lists anything shown twice on a page. Shows no window and saves
/// nothing. Exits 1 when something is listed twice.
@MainActor
enum ListDump {
    static func run(into url: URL) -> Int32 {
        let prefs = Preferences.shared
        let store = SessionStore()
        store.desktopIdleLimit = prefs.desktopIdleLimit.interval
        store.restore(from: IslandController.sessionsFile)
        if prefs.discoverSessions { store.discoverSessionsNow() }
        store.discoverSubagents()
        store.checkInterrupts()
        store.checkShellCommands()
        let jobs = JobsStore()
        jobs.restore(from: IslandController.jobsSeenFile)
        jobs.restoreReportedCrons(from: IslandController.reportedCronsFile)
        jobs.refreshNow(backgroundJobs: prefs.trackJobs, scheduled: prefs.scheduledSources, cowork: prefs.trackCowork,
                        chats: prefs.trackChats)
        let now = Date()
        let rows = IslandLists.compose(sessions: store, jobs: jobs, now: now)
        let duplicates = IslandLists.duplicates(rows)
        var text = "# MacIsland lists at \(ISO8601DateFormatter().string(from: now))\n"
        text += "# sources: \(jobs.sourceCounts)\n"
        text += "# page\tgroup\tkind\tid\tidentities\n"
        text += rows.map(\.line).joined(separator: "\n") + "\n"
        text += "# \(rows.count) rows; \(duplicates.count) listed twice\n"
        for dup in duplicates {
            text += "# DUPLICATE on \(dup.page): \(dup.identity) as \(dup.rows.map { "\($0.kind) \($0.id) (\($0.group))" }.joined(separator: " and "))\n"
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
        print("\(rows.count) rows, \(duplicates.count) duplicates -> \(url.path)")
        return duplicates.isEmpty ? 0 : 1
    }
}
