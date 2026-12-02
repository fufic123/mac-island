import Foundation

/// A semantic version: `1.2.3`, `v1.2.3`, `1.2.3-beta.2`. Missing parts count as 0, so `0.4`
/// equals `0.4.0`. Build metadata (`+…`) is ignored, as semver says.
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let numbers: [Int]
    public let prerelease: [String]

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        let core: Substring
        if let dash = text.firstIndex(of: "-") {
            core = text[..<dash]
            prerelease = text[text.index(after: dash)...].split(separator: ".").map(String.init)
            if prerelease.isEmpty { return nil }
        } else {
            core = text[...]
            prerelease = []
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let n = Int(part), n >= 0 else { return nil }
            numbers.append(n)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.numbers = numbers
    }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func == (a: Self, b: Self) -> Bool { !(a < b) && !(b < a) }
    public func hash(into hasher: inout Hasher) {
        var trimmed = numbers
        while trimmed.count > 3, trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
        hasher.combine(prerelease)
    }

    public static func < (a: Self, b: Self) -> Bool {
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let l = i < a.numbers.count ? a.numbers[i] : 0, r = i < b.numbers.count ? b.numbers[i] : 0
            if l != r { return l < r }
        }
        // A prerelease comes before its release.
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true): return false
        case (false, true): return true
        case (true, false): return false
        case (false, false): break
        }
        for i in 0..<max(a.prerelease.count, b.prerelease.count) {
            guard i < a.prerelease.count else { return true }
            guard i < b.prerelease.count else { return false }
            let l = a.prerelease[i], r = b.prerelease[i]
            if l == r { continue }
            switch (Int(l), Int(r)) {
            case let (x?, y?): return x < y
            case (.some, nil): return true // numeric identifiers sort before alphanumeric ones
            case (nil, .some): return false
            case (nil, nil): return l < r
            }
        }
        return false
    }

    /// `latest` is newer than `current`. An unreadable version is never newer, and an unreadable
    /// current version (a dev build) is never behind.
    public static func isNewer(_ latest: String, than current: String) -> Bool {
        guard let l = SemanticVersion(latest), let c = SemanticVersion(current) else { return false }
        return c < l
    }
}

/// The latest GitHub release, as `GET /repos/{owner}/{repo}/releases/latest` describes it.
public struct ReleaseInfo: Equatable, Sendable {
    public let version: String
    public let zipURL: URL
    public let pageURL: URL
    public let notes: String

    public static let zipAssetName = "MacIsland.zip"
    public static let repository = "fufic123/mac-island"
    public static let latestAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    /// Where to download by hand when installing fails.
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!

    public init(version: String, zipURL: URL, pageURL: URL = ReleaseInfo.releasesPage, notes: String = "") {
        self.version = version
        self.zipURL = zipURL
        self.pageURL = pageURL
        self.notes = notes
    }

    /// The release's version (tag without its `v`) and its MacIsland.zip download, or nil when
    /// the JSON isn't a usable release: a draft, no readable tag, or no zip asset on an allowed
    /// GitHub download host (UpdateSecurity.isAllowedDownload).
    public static func parse(_ data: Data) -> ReleaseInfo? {
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              release.draft != true,
              let version = SemanticVersion(release.tagName),
              let zip = release.assets.first(where: { $0.name == zipAssetName }),
              let zipURL = URL(string: zip.browserDownloadUrl), UpdateSecurity.isAllowedDownload(zipURL)
        else { return nil }
        let page = release.htmlUrl.flatMap(URL.init(string:)).flatMap { UpdateSecurity.isAllowedPage($0) ? $0 : nil } ?? releasesPage
        return ReleaseInfo(version: version.description, zipURL: zipURL, pageURL: page, notes: release.body ?? "")
    }

    private struct Release: Decodable {
        let tagName: String
        let htmlUrl: String?
        let body: String?
        let draft: Bool?
        let assets: [Asset]
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", htmlUrl = "html_url", body, draft, assets }
    }

    private struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: String
        enum CodingKeys: String, CodingKey { case name, browserDownloadUrl = "browser_download_url" }
    }
}

/// Whether the island may be used, given what's installed and what's out. The island is held
/// only while the update can install itself; once it can't (any failure: permissions, signature,
/// translocation, network), it's a banner with the download link and the island keeps working.
public enum UpdateGate: Equatable, Sendable {
    /// Up to date (or nothing known newer): the island works as usual.
    case open
    /// A newer version is out and nothing is installing it yet.
    case required(version: String)
    /// Downloading and swapping in the new version.
    case installing(version: String)
    /// A newer version is out but can't be installed from here: the island stays usable and
    /// shows "Update available" with a link to download it by hand.
    case available(version: String)

    /// `error`: why installing failed or can't be tried (the reason is only logged).
    public static func decide(current: String, latest: String?, isInstalling: Bool, error: String?) -> UpdateGate {
        guard let latest, SemanticVersion.isNewer(latest, than: current) else { return .open }
        if isInstalling { return .installing(version: latest) }
        if error != nil { return .available(version: latest) }
        return .required(version: latest)
    }

    /// The session lists, peeks and panels are hidden behind the update only while it can install.
    public var blocksIsland: Bool {
        switch self {
        case .required, .installing: true
        case .open, .available: false
        }
    }

    /// The non-blocking "Update available → Download" banner is shown.
    public var offersDownload: Bool {
        if case .available = self { return true }
        return false
    }

    /// Install by itself only from `.required`: never twice at once, and a failure waits for
    /// the next release rather than retrying in a loop.
    public func shouldAutoInstall(enabled: Bool) -> Bool {
        if case .required = self { return enabled }
        return false
    }
}

/// When the app must not update itself at all.
public enum UpdatePolicy {
    public static let disableVariable = "MAC_ISLAND_NO_UPDATE"

    public enum Skip: Equatable, Sendable {
        case demo, screenshots, disabledByEnvironment, notBundled
    }

    /// Why this process must neither check for nor install updates, or nil when it may.
    public static func skipReason(arguments: [String], environment: [String: String], bundlePath: String) -> Skip? {
        if arguments.contains("--demo") { return .demo }
        if arguments.contains("--render-screenshots") || arguments.contains("--dump-lists") { return .screenshots }
        if let value = environment[disableVariable], !value.isEmpty, value != "0" { return .disabledByEnvironment }
        // `swift run` runs a bare executable from .build: there's no app to replace.
        if !bundlePath.hasSuffix(".app") && !bundlePath.hasSuffix(".app/") { return .notBundled }
        return nil
    }

    /// Why the running app can't update itself, checked before anything is downloaded: nil when
    /// it can. `bundleWritable` is false when the app belongs to another user or root (say, it was
    /// copied in by an administrator), which a rename out of the folder needs.
    public static func cannotInstall(signature: UpdateSecurity.SignatureDecision, bundlePath: String,
                                     parentWritable: Bool, bundleWritable: Bool) -> String? {
        if case .refuse(let reason) = signature { return reason }
        if let blocker = installBlocker(bundlePath: bundlePath, parentWritable: parentWritable) { return blocker }
        if !bundleWritable { return "\((bundlePath as NSString).lastPathComponent) belongs to another user." }
        return nil
    }

    /// Why the app at `bundlePath` can't be replaced in place, or nil when it can.
    public static func installBlocker(bundlePath: String, parentWritable: Bool) -> String? {
        if bundlePath.contains("/AppTranslocation/") {
            return "macOS is running Mac Island from a temporary copy. Move it to Applications and open it again."
        }
        if !parentWritable {
            return "Mac Island can't write to \((bundlePath as NSString).deletingLastPathComponent)."
        }
        return nil
    }
}

/// When to look for a new release.
public enum UpdateSchedule {
    /// The first check, shortly after launch so startup isn't slowed.
    public static let launchDelay: TimeInterval = 5
    /// Then every six hours.
    public static let interval: TimeInterval = 6 * 60 * 60
    /// After a failed check (offline, rate-limited), sooner than the full interval.
    public static let retryAfterFailure: TimeInterval = 30 * 60

    /// Seconds until the next check, given how the last one went (nil: none yet).
    public static func delay(lastCheckSucceeded: Bool?) -> TimeInterval {
        switch lastCheckSucceeded {
        case nil: launchDelay
        case true?: interval
        case false?: retryAfterFailure
        }
    }
}

/// What an update may be fetched from and what it must be signed as. Everything here fails closed:
/// anything not positively allowed is refused.
public enum UpdateSecurity {
    /// The hosts a release zip may come from, the initial URL and every redirect alike. Matched
    /// exactly, so `github.com.evil.com` or `evilgithub.com` don't pass.
    public static let downloadHosts: Set<String> = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    public static let apiHost = "api.github.com"

    /// The bundle id the update must carry.
    public static let bundleIdentifier = "com.fufic123.macisland"
    /// SHA-1 of the "MacIsland Local Signing" certificate that scripts/bundle.sh signs releases with
    /// (`security find-certificate -c "MacIsland Local Signing" -Z`).
    public static let signingCertificateSHA1 = "b24f5b09908c5d569812c55bc090576e6b2fdb3e"
    /// Built into the binary, so a downloaded app must be this app from this certificate whatever
    /// the running copy says about itself.
    public static let pinnedRequirement =
        "identifier \"\(bundleIdentifier)\" and certificate leaf = H\"\(signingCertificateSHA1)\""

    /// An https URL on an exact host from `hosts`, on the default port, without credentials.
    static func isHTTPS(_ url: URL?, on hosts: Set<String>) -> Bool {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), hosts.contains(host),
              components.port == nil || components.port == 443,
              components.user == nil, components.password == nil
        else { return false }
        return true
    }

    /// The release zip (or a redirect on the way to it) may be downloaded from `url`.
    public static func isAllowedDownload(_ url: URL?) -> Bool { isHTTPS(url, on: downloadHosts) }

    /// `url` is the GitHub API, where the latest release is looked up.
    public static func isAllowedAPI(_ url: URL?) -> Bool { isHTTPS(url, on: [apiHost]) }

    /// The release page offered for the manual download.
    public static func isAllowedPage(_ url: URL?) -> Bool { isHTTPS(url, on: ["github.com"]) }

    /// How the running app is signed, as far as it could be read.
    public enum RunningSignature: Equatable, Sendable {
        /// Signed with a certificate; carries its designated requirement, if it could be read.
        case certificate(designatedRequirement: String?)
        /// Ad-hoc signed: no certificate, so nothing to hold an update to.
        case adHoc
        /// The signing information couldn't be read (the OSStatus of the failure).
        case unreadable(status: Int32)
    }

    public enum SignatureDecision: Equatable, Sendable {
        /// Install only if the update meets every one of these requirements.
        case verify(requirements: [String])
        /// Don't install by itself; the manual download is offered instead.
        case refuse(reason: String)
    }

    /// What the update's signature is checked against. A build whose own signature is ad-hoc or
    /// unreadable has no identity to compare with, so it never installs by itself.
    public static func signatureDecision(for running: RunningSignature) -> SignatureDecision {
        switch running {
        case .adHoc:
            return .refuse(reason: "This copy of Mac Island isn't signed with the release certificate, so it can't verify updates.")
        case .unreadable(let status):
            return .refuse(reason: "Couldn't read this app's own signature (\(status)), so the update can't be verified.")
        case .certificate(let designated):
            guard let designated, !designated.isEmpty else {
                return .refuse(reason: "Couldn't read this app's signing requirement, so the update can't be verified.")
            }
            return .verify(requirements: designated == pinnedRequirement ? [pinnedRequirement] : [designated, pinnedRequirement])
        }
    }
}

/// The steps of installing an update, in the order they run. The quarantine flag comes off only
/// once the download is known to be Mac Island at the right version with the right signature.
public enum UpdateStep: Equatable, Sendable, CaseIterable {
    case download, unzip, checkBundleIdentifier, checkVersion, checkSignature, removeQuarantine, stage, swap, relaunch

    static let checks: [UpdateStep] = [.checkBundleIdentifier, .checkVersion, .checkSignature]

    /// The order Updater.install runs.
    public static let plan: [UpdateStep] = [
        .download, .unzip, .checkBundleIdentifier, .checkVersion, .checkSignature, .removeQuarantine, .stage, .swap, .relaunch,
    ]

    /// Every check runs, once, after unzipping and before the quarantine flag is removed, and the
    /// app is staged or swapped only after all of that.
    public static func isSafe(_ plan: [UpdateStep]) -> Bool {
        guard Set(plan).count == plan.count,
              let unzip = plan.firstIndex(of: .unzip),
              let unquarantine = plan.firstIndex(of: .removeQuarantine),
              let stage = plan.firstIndex(of: .stage),
              let swap = plan.firstIndex(of: .swap),
              let download = plan.firstIndex(of: .download), download < unzip
        else { return false }
        for check in checks {
            guard let i = plan.firstIndex(of: check), unzip < i, i < unquarantine else { return false }
        }
        return unquarantine < stage && stage < swap && (plan.firstIndex(of: .relaunch).map { swap < $0 } ?? true)
    }
}
