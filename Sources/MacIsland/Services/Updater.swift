import AppKit
import IslandCore
import Security
import os

private let log = Logger(subsystem: "com.fufic123.macisland", category: "update")

/// Updates the app from the GitHub releases: finds a newer release, downloads its zip, checks the
/// app inside (bundle id, version, signature against a pinned requirement), swaps it in place of the running bundle, then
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
        guard UpdateSecurity.isAllowedAPI(ReleaseInfo.latestAPI) else { throw UpdateError("The update address isn't GitHub's API.") }
        var request = URLRequest(url: ReleaseInfo.latestAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacIsland/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request,
                                                                delegate: RedirectGuard(allow: UpdateSecurity.isAllowedAPI))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError("GitHub answered \(status).") }
        guard UpdateSecurity.isAllowedAPI(response.url) else { throw UpdateError("The update check was answered by another host.") }
        guard let release = ReleaseInfo.parse(data) else { throw UpdateError("The latest release has no MacIsland.zip.") }
        return SemanticVersion.isNewer(release.version, than: currentVersion) ? release : nil
    }

    /// Downloads, verifies and swaps in the update, then relaunches. Returns only on failure,
    /// leaving the installed app as it was. Runs UpdateStep.plan in order, so the quarantine flag
    /// comes off only after the bundle id, version and signature checks have passed.
    static func install(_ update: ReleaseInfo) async throws {
        if let skip = skipReason { throw UpdateError("Updates are off in this build (\(skip)).") }
        guard UpdateStep.isSafe(UpdateStep.plan) else { throw UpdateError("The update steps are out of order; not installing.") }
        // Before downloading anything: a build that can't vouch for its own signature can't
        // verify the update's either.
        if let reason = cannotInstallReason() { throw UpdateError(reason) }
        let requirements: [String]
        switch UpdateSecurity.signatureDecision(for: runningSignature()) {
        case .refuse(let reason): throw UpdateError(reason)
        case .verify(let list): requirements = list
        }
        let fm = FileManager.default
        let target = Bundle.main.bundleURL.standardizedFileURL
        let parent = target.deletingLastPathComponent()

        let work = fm.temporaryDirectory.appendingPathComponent("MacIslandUpdate-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let zip = work.appendingPathComponent(ReleaseInfo.zipAssetName)
        let unpacked = work.appendingPathComponent("unpacked")
        let newApp = unpacked.appendingPathComponent("MacIsland.app")
        // Staged next to the installed app (same volume), so the swap is two renames.
        let staged = parent.appendingPathComponent(".MacIsland-\(UUID().uuidString).app")
        let old = parent.appendingPathComponent(".MacIsland-old-\(UUID().uuidString).app")
        var info: NSDictionary?

        for step in UpdateStep.plan {
            switch step {
            case .download:
                try await download(update.zipURL, to: zip)
            case .unzip:
                try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], "Couldn't unzip the download.")
                info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
                guard info != nil else { throw UpdateError("The download has no app in it.") }
            case .checkBundleIdentifier:
                let identifier = info?["CFBundleIdentifier"] as? String
                guard identifier == UpdateSecurity.bundleIdentifier, identifier == Bundle.main.bundleIdentifier else {
                    throw UpdateError("The download is \(identifier ?? "another app"), not Mac Island.")
                }
            case .checkVersion:
                let version = info?["CFBundleShortVersionString"] as? String
                guard let version, SemanticVersion(version) == SemanticVersion(update.version) else {
                    throw UpdateError("The download is version \(version ?? "?"), not \(update.version).")
                }
            case .checkSignature:
                try verifySignature(newApp, against: requirements)
            case .removeQuarantine:
                // Downloaded files are quarantined; a quarantined, self-signed app would be stopped
                // by Gatekeeper when it's opened again. Only now that it's verified.
                try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path], "")
            case .stage:
                do {
                    try run("/usr/bin/ditto", [newApp.path, staged.path], "Couldn't copy the new app next to the old one.")
                    try verifySignature(staged, against: requirements)
                } catch {
                    try? fm.removeItem(at: staged)
                    throw error
                }
            case .swap:
                do {
                    try fm.moveItem(at: target, to: old)
                } catch {
                    try? fm.removeItem(at: staged)
                    throw UpdateError("Couldn't move the old app aside: \(error.localizedDescription)")
                }
                do {
                    try fm.moveItem(at: staged, to: target)
                } catch {
                    try? fm.moveItem(at: old, to: target)
                    try? fm.removeItem(at: staged)
                    throw UpdateError("Couldn't put the new app in place: \(error.localizedDescription)")
                }
            case .relaunch:
                relaunch(target: target, removing: old)
            }
        }
        log.info("Installed \(update.version, privacy: .public); quitting to relaunch")
        await MainActor.run { NSApp.terminate(nil) }
    }

    /// Why this copy can't update itself (signature, translocation, a folder or bundle this user
    /// can't write), or nil when it can. Checked before downloading; then the island only offers
    /// the download instead of holding the user behind an update that can't install.
    static func cannotInstallReason() -> String? {
        let fm = FileManager.default
        let target = Bundle.main.bundleURL.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        return UpdatePolicy.cannotInstall(signature: UpdateSecurity.signatureDecision(for: runningSignature()),
                                          bundlePath: target.path,
                                          parentWritable: fm.isWritableFile(atPath: parent.path),
                                          bundleWritable: fm.isWritableFile(atPath: target.path))
    }

    /// Downloads the zip, refusing any URL or redirect off the allowed GitHub hosts.
    private static func download(_ url: URL, to destination: URL) async throws {
        guard UpdateSecurity.isAllowedDownload(url) else {
            throw UpdateError("The update isn't hosted on GitHub (\(url.host ?? "?")); not downloading it.")
        }
        do {
            let (file, response) = try await URLSession.shared.download(
                from: url, delegate: RedirectGuard(allow: UpdateSecurity.isAllowedDownload))
            defer { try? FileManager.default.removeItem(at: file) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw UpdateError("The download failed (HTTP \(status)).") }
            guard UpdateSecurity.isAllowedDownload(response.url) else {
                throw UpdateError("The download came from \(response.url?.host ?? "an unknown host"), not GitHub.")
            }
            try FileManager.default.moveItem(at: file, to: destination)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError("The download failed: \(error.localizedDescription)")
        }
    }

    /// Waits for this process to quit (only one island runs at a time), opens the new app and
    /// removes the old one. Detached, so it outlives us.
    private static func relaunch(target: URL, removing old: URL) {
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
    }

    /// How this app is signed. Any failure to read it is `.unreadable`, never `.adHoc` or signed.
    static func runningSignature() -> UpdateSecurity.RunningSignature {
        var me: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &me)
        guard status == errSecSuccess, let me else { return .unreadable(status: status) }
        var info: CFDictionary?
        status = SecCodeCopySigningInformation(me, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard status == errSecSuccess, let dict = info as? [String: Any] else { return .unreadable(status: status) }
        let flags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let certificates = dict[kSecCodeInfoCertificates as String] as? [Any] ?? []
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 || certificates.isEmpty { return .adHoc }
        var requirement: SecRequirement?
        status = SecCodeCopyDesignatedRequirement(me, [], &requirement)
        guard status == errSecSuccess, let requirement else { return .unreadable(status: status) }
        var text: CFString?
        status = SecRequirementCopyString(requirement, [], &text)
        guard status == errSecSuccess, let text else { return .unreadable(status: status) }
        return .certificate(designatedRequirement: text as String)
    }

    /// The app at `app` must be validly signed (all architectures, nested code, strictly) and meet
    /// every requirement. Anything that can't be read or checked is a failure.
    private static func verifySignature(_ app: URL, against requirements: [String]) throws {
        guard !requirements.isEmpty else { throw UpdateError("No signing requirement to check the update against.") }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError("Couldn't read the update's signature.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        for text in requirements {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
                throw UpdateError("Couldn't build the signing requirement.")
            }
            let status = SecStaticCodeCheckValidity(code, flags, requirement)
            guard status == errSecSuccess else {
                throw UpdateError("The update isn't signed like this app (\(status)); not installing it.")
            }
        }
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

/// Follows a redirect only to a URL `allow` accepts; otherwise the 3xx itself is the answer,
/// which the caller rejects as not 200.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allow: @Sendable (URL?) -> Bool
    init(allow: @escaping @Sendable (URL?) -> Bool) { self.allow = allow }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        allow(request.url) ? request : nil
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
