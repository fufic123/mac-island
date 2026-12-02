import AppKit
import IslandCore
import Security
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "update")

/// Updates the app from the GitHub releases: finds a newer release, downloads its zip, checks the
/// app inside (bundle id, version, signature), swaps it in place of the running bundle, then
/// relaunches it from a small detached shell and quits.
enum Updater {
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Why this process never updates (demo, screenshots, MAC_ISLAND_NO_UPDATE, `swift run`), or nil.
    static var skipReason: UpdatePolicy.Skip? {
        UpdatePolicy.skipReason(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment,
                                bundlePath: Bundle.main.bundleURL.path)
    }

    /// The latest release if it is newer than this app, nil if not.
    static func check() async throws -> ReleaseInfo? {
        var request = URLRequest(url: ReleaseInfo.latestAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacIsland/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError("GitHub answered \(status).") }
        guard let release = ReleaseInfo.parse(data) else { throw UpdateError("The latest release has no MacIsland.zip.") }
        return SemanticVersion.isNewer(release.version, than: currentVersion) ? release : nil
    }

    /// Downloads, verifies and swaps in the update, then relaunches. Returns only on failure,
    /// leaving the installed app as it was.
    static func install(_ update: ReleaseInfo) async throws {
        if let skip = skipReason { throw UpdateError("Updates are off in this build (\(skip)).") }
        let fm = FileManager.default
        let target = Bundle.main.bundleURL.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        if let blocker = UpdatePolicy.installBlocker(bundlePath: target.path,
                                                     parentWritable: fm.isWritableFile(atPath: parent.path)
                                                         && fm.isWritableFile(atPath: target.path)) {
            throw UpdateError(blocker)
        }

        let work = fm.temporaryDirectory.appendingPathComponent("MacIslandUpdate-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let zip = work.appendingPathComponent(ReleaseInfo.zipAssetName)
        do {
            let (download, response) = try await URLSession.shared.download(from: update.zipURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw UpdateError("The download failed (HTTP \(status)).") }
            try fm.moveItem(at: download, to: zip)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError("The download failed: \(error.localizedDescription)")
        }
        let unpacked = work.appendingPathComponent("unpacked")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], "Couldn't unzip the download.")
        let newApp = unpacked.appendingPathComponent("MacIsland.app")
        guard fm.fileExists(atPath: newApp.appendingPathComponent("Contents/Info.plist").path),
              let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        else { throw UpdateError("The download has no app in it.") }
        let identifier = info["CFBundleIdentifier"] as? String
        guard identifier == Bundle.main.bundleIdentifier else {
            throw UpdateError("The download is \(identifier ?? "another app"), not Mac Island.")
        }
        let version = info["CFBundleShortVersionString"] as? String
        guard let version, SemanticVersion(version) == SemanticVersion(update.version) else {
            throw UpdateError("The download is version \(version ?? "?"), not \(update.version).")
        }
        // Downloaded files are quarantined; a quarantined, self-signed app would be stopped by
        // Gatekeeper when it's opened again.
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path], "")
        try verifySignature(newApp)

        // Stage next to the installed app (same volume), so the swap is two renames.
        let staged = parent.appendingPathComponent(".MacIsland-\(UUID().uuidString).app")
        let old = parent.appendingPathComponent(".MacIsland-old-\(UUID().uuidString).app")
        do {
            try run("/usr/bin/ditto", [newApp.path, staged.path], "Couldn't copy the new app next to the old one.")
            try fm.moveItem(at: target, to: old)
            do {
                try fm.moveItem(at: staged, to: target)
            } catch {
                try? fm.moveItem(at: old, to: target)
                throw UpdateError("Couldn't put the new app in place: \(error.localizedDescription)")
            }
        } catch {
            try? fm.removeItem(at: staged)
            throw (error as? UpdateError) ?? UpdateError(error.localizedDescription)
        }

        // Waits for this process to quit (only one island runs at a time), opens the new app and
        // removes the old one. Detached, so it outlives us.
        let script = """
        for _ in $(seq 1 50); do kill -0 "$1" 2>/dev/null || break; sleep 0.2; done
        sleep 1
        open "$2"
        rm -rf "$3"
        """
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", script, "relaunch", String(ProcessInfo.processInfo.processIdentifier),
                              target.path, old.path]
        relaunch.standardInput = FileHandle.nullDevice
        relaunch.standardOutput = FileHandle.nullDevice
        relaunch.standardError = FileHandle.nullDevice
        do {
            try relaunch.run()
        } catch {
            // The new app is in place; it starts at next login or when opened.
            log.error("Couldn't start the relaunch: \(error.localizedDescription, privacy: .public)")
        }
        log.info("Installed \(update.version, privacy: .public); quitting to relaunch")
        await MainActor.run { NSApp.terminate(nil) }
    }

    /// The new app must be validly signed. When this app is signed with a certificate (the release
    /// identity), the new one must meet this app's designated requirement too: same bundle id and
    /// same certificate. An ad-hoc signed app has no certificate to match, so only validity counts.
    private static func verifySignature(_ app: URL) throws {
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode else {
            throw UpdateError("Couldn't read the update's signature.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        var requirement: SecRequirement?
        var me: SecStaticCode?
        if SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &me) == errSecSuccess, let me,
           !isAdHoc(me), SecCodeCopyDesignatedRequirement(me, [], &requirement) == errSecSuccess {
            let status = SecStaticCodeCheckValidity(newCode, flags, requirement)
            guard status == errSecSuccess else {
                throw UpdateError("The update isn't signed like this app (\(status)); not installing it.")
            }
        } else {
            let status = SecStaticCodeCheckValidity(newCode, flags, nil)
            guard status == errSecSuccess else { throw UpdateError("The update's signature is invalid (\(status)).") }
        }
    }

    private static func isAdHoc(_ code: SecStaticCode) -> Bool {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return true }
        let flags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        return flags & SecCodeSignatureFlags.adhoc.rawValue != 0 || dict[kSecCodeInfoCertificates as String] == nil
    }

    private static func run(_ tool: String, _ arguments: [String], _ failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError(failure.isEmpty ? "\(tool) failed." : failure) }
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
