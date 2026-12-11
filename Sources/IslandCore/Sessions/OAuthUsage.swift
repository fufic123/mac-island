import Foundation

/// Plan limits straight from Anthropic, for when Claude Code's status line doesn't report them
/// (Claude Code inside Claude Desktop never runs it). Reads Claude Code's own OAuth token, never
/// refreshes or writes it; asks at most every 5 minutes.
public final class OAuthUsage: @unchecked Sendable {
    public static let shared = OAuthUsage()
    public static let pollInterval: TimeInterval = 300

    private let lock = NSLock()
    private var token: (value: String, expiresAt: Date)?
    private var lastFetch: Date?
    private var last: UsageLimits?

    /// The latest limits; fetches again when `allowFetch` and the last try is 5 minutes old.
    public func limits(allowFetch: Bool, now: Date = .now) async -> UsageLimits? {
        let due: Bool = lock.withLock {
            guard allowFetch, lastFetch.map({ now.timeIntervalSince($0) >= Self.pollInterval }) ?? true else { return false }
            lastFetch = now
            return true
        }
        guard due else { return lock.withLock { last } }
        let fetched = await fetch(now: now)
        return lock.withLock {
            if let fetched { last = fetched }
            return last
        }
    }

    private func fetch(now: Date) async -> UsageLimits? {
        guard let token = accessToken(now: now),
              let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        if status == 401 { lock.withLock { self.token = nil } }
        guard status == 200 else { return nil }
        return Self.decode(data, now: now)
    }

    /// `{"five_hour": {"utilization": 12.0, "resets_at": "2025-…Z"}, "seven_day": {…}}`.
    public static func decode(_ data: Data, now: Date) -> UsageLimits? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func window(_ key: String) -> UsageLimits.Window? {
            guard let raw = root[key] as? [String: Any],
                  let used = (raw["utilization"] as? NSNumber)?.doubleValue,
                  let resets = (raw["resets_at"] as? String).flatMap(date) else { return nil }
            return .init(usedPercent: min(max(used, 0), 100), resetsAt: resets)
        }
        let result = UsageLimits(fiveHour: window("five_hour"), sevenDay: window("seven_day"), updatedAt: now)
        return result.fiveHour == nil && result.sevenDay == nil ? nil : result
    }

    private static func date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    /// Claude Code's token, cached until it expires: ~/.claude/.credentials.json, else the
    /// Keychain item read through /usr/bin/security (the tool Claude Code writes it with, so
    /// already trusted: no password prompt, unlike SecItemCopyMatching from this app).
    private func accessToken(now: Date) -> String? {
        if let token = lock.withLock({ token }), token.expiresAt > now { return token.value }
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        guard let data = (try? Data(contentsOf: file)) ?? Self.keychainItem(),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let value = oauth["accessToken"] as? String, !value.isEmpty else { return nil }
        let expiresMs = (oauth["expiresAt"] as? NSNumber)?.doubleValue
        let expiresAt = expiresMs.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now.addingTimeInterval(Self.pollInterval)
        guard expiresAt > now else { return nil }
        lock.withLock { token = (value, expiresAt) }
        return value
    }

    private static func keychainItem() -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }
}
