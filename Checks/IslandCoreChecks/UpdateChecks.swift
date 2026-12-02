// A newer release must be installed before the island is usable: versions, the releases JSON,
// the gate, when updating is off, and how often to check. Nothing here talks to GitHub.
import Foundation
import IslandCore

@MainActor
func runUpdateChecks() {
    // MARK: Versions
    let v = { (s: String) in SemanticVersion(s) }
    check(SemanticVersion.isNewer("0.3.24", than: "0.3.23"), "0.3.24 is newer than 0.3.23")
    check(SemanticVersion.isNewer("0.3.10", than: "0.3.9"), "versions compare by number, not text")
    check(SemanticVersion.isNewer("v0.4.0", than: "0.3.23") && v("v1.2.3") == v("1.2.3"), "a v prefix is ignored")
    check(!SemanticVersion.isNewer("0.3.23", than: "0.3.23") && v("0.4") == v("0.4.0"), "the same version isn't newer")
    check(!SemanticVersion.isNewer("0.3.22", than: "0.3.23"), "an older release isn't newer")
    check(v("1.0.0-beta.1")! < v("1.0.0")! && SemanticVersion.isNewer("1.0.0", than: "1.0.0-rc.1"),
          "a prerelease comes before its release")
    check(v("1.0.0-alpha")! < v("1.0.0-alpha.1")! && v("1.0.0-alpha.1")! < v("1.0.0-beta")!
          && v("1.0.0-beta.2")! < v("1.0.0-beta.11")! && v("1.0.0-rc.1")! < v("1.0.0-rc.a")!,
          "prerelease identifiers compare as semver says")
    check(SemanticVersion.isNewer("0.4.0-beta.1", than: "0.3.23"), "a prerelease of a later version is newer")
    check(v("garbage") == nil && !SemanticVersion.isNewer("garbage", than: "0.3.23")
          && !SemanticVersion.isNewer("0.4.0", than: "dev"), "an unreadable version never asks for an update")

    // MARK: The releases JSON
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let fixture = (try? Data(contentsOf: root.appendingPathComponent("Fixtures/releases/latest.json"))) ?? Data()
    let release = ReleaseInfo.parse(fixture)
    check(release?.version == "0.3.24", "the latest release's version is read from its tag")
    check(release?.zipURL.absoluteString == "https://github.com/fufic123/mac-island/releases/download/v0.3.24/MacIsland.zip",
          "the zip asset is picked, not the dmg")
    check(release?.pageURL.absoluteString == "https://github.com/fufic123/mac-island/releases/tag/v0.3.24",
          "the release page is kept for the manual download")
    let json = (try? JSONSerialization.jsonObject(with: fixture)) as? [String: Any] ?? [:]
    func variant(_ change: (inout [String: Any]) -> Void) -> ReleaseInfo? {
        var copy = json
        change(&copy)
        return ReleaseInfo.parse((try? JSONSerialization.data(withJSONObject: copy)) ?? Data())
    }
    check(variant { $0["assets"] = [($0["assets"] as? [[String: Any]])?.first ?? [:]] } == nil, "a release without the zip is ignored")
    check(variant { $0["draft"] = true } == nil, "a draft is ignored")
    check(variant { $0["assets"] = [["name": "MacIsland.zip", "browser_download_url": "http://example.com/MacIsland.zip"]] } == nil,
          "a zip not served over https is ignored")
    check(ReleaseInfo.parse(Data("{\"message\":\"API rate limit exceeded\"}".utf8)) == nil, "an API error isn't a release")

    // MARK: The gate
    check(UpdateGate.decide(current: "0.3.24", latest: "0.3.24", isInstalling: false, error: nil) == .open, "up to date: the island is open")
    check(UpdateGate.decide(current: "0.3.23", latest: nil, isInstalling: false, error: nil) == .open, "no release known: open")
    check(UpdateGate.decide(current: "0.4.0", latest: "0.3.24", isInstalling: false, error: "x") == .open, "a newer build than the release: open")
    let required = UpdateGate.decide(current: "0.3.23", latest: "0.3.24", isInstalling: false, error: nil)
    check(required == .required(version: "0.3.24") && required.blocksIsland, "a newer release blocks the island")
    let installing = UpdateGate.decide(current: "0.3.23", latest: "0.3.24", isInstalling: true, error: "old")
    check(installing == .installing(version: "0.3.24") && installing.blocksIsland, "installing still blocks the island")
    let failed = UpdateGate.decide(current: "0.3.23", latest: "0.3.24", isInstalling: false, error: "offline")
    check(failed == .available(version: "0.3.24") && !failed.blocksIsland && failed.offersDownload,
          "a failed install turns into the download banner and the island stays usable")
    check(!required.offersDownload && !installing.offersDownload && !UpdateGate.open.offersDownload
          && !UpdateGate.open.blocksIsland, "the banner is only for an update that can't install")
    check(UpdateGate.decide(current: "0.3.24", latest: "0.3.24", isInstalling: false, error: "x") == .open,
          "an error about a release already installed shows nothing")
    check(required.shouldAutoInstall(enabled: true) && !required.shouldAutoInstall(enabled: false),
          "it installs by itself only with automatic updates on")
    check(!installing.shouldAutoInstall(enabled: true) && !failed.shouldAutoInstall(enabled: true)
          && !UpdateGate.open.shouldAutoInstall(enabled: true), "never installs twice or loops after a failure")

    // MARK: When updating is off
    let app = "/Applications/MacIsland.app"
    check(UpdatePolicy.skipReason(arguments: ["MacIsland"], environment: [:], bundlePath: app) == nil, "an installed app updates")
    check(UpdatePolicy.skipReason(arguments: ["MacIsland", "--demo"], environment: [:], bundlePath: app) == .demo, "demo mode never updates")
    check(UpdatePolicy.skipReason(arguments: ["MacIsland", "--render-screenshots", "/tmp/x"], environment: [:], bundlePath: app) == .screenshots,
          "rendering screenshots never updates")
    check(UpdatePolicy.skipReason(arguments: ["MacIsland"], environment: ["MAC_ISLAND_NO_UPDATE": "1"], bundlePath: app) == .disabledByEnvironment,
          "MAC_ISLAND_NO_UPDATE=1 turns updates off")
    check(UpdatePolicy.skipReason(arguments: ["MacIsland"], environment: ["MAC_ISLAND_NO_UPDATE": "0"], bundlePath: app) == nil,
          "MAC_ISLAND_NO_UPDATE=0 leaves them on")
    check(UpdatePolicy.skipReason(arguments: ["MacIsland"], environment: [:], bundlePath: "/repo/.build/debug") == .notBundled,
          "`swift run` (no .app bundle) never updates")
    check(UpdatePolicy.installBlocker(bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/MacIsland.app", parentWritable: true) != nil,
          "a translocated app isn't replaced")
    check(UpdatePolicy.installBlocker(bundlePath: app, parentWritable: false)?.contains("/Applications") == true,
          "no write permission is reported with the folder")
    check(UpdatePolicy.installBlocker(bundlePath: app, parentWritable: true) == nil, "a writable install can be replaced")

    // Checked before downloading: anything that can't install here only offers the download.
    let pinnedDecision = UpdateSecurity.SignatureDecision.verify(requirements: [UpdateSecurity.pinnedRequirement])
    check(UpdatePolicy.cannotInstall(signature: pinnedDecision, bundlePath: app, parentWritable: true, bundleWritable: true) == nil,
          "a signed copy this user owns in a writable folder installs by itself")
    check(UpdatePolicy.cannotInstall(signature: pinnedDecision, bundlePath: app, parentWritable: false, bundleWritable: true) != nil,
          "an Applications folder this user can't write (not an admin) can't install")
    check(UpdatePolicy.cannotInstall(signature: pinnedDecision, bundlePath: app, parentWritable: true, bundleWritable: false) != nil,
          "an app owned by root or another user can't install")
    check(UpdatePolicy.cannotInstall(signature: .refuse(reason: "ad-hoc"), bundlePath: app, parentWritable: true, bundleWritable: true) == "ad-hoc",
          "a signature that can't verify updates can't install")
    check(UpdatePolicy.cannotInstall(signature: pinnedDecision, bundlePath: "/private/var/folders/x/AppTranslocation/A/d/MacIsland.app",
                                     parentWritable: true, bundleWritable: true) != nil, "a translocated copy can't install")
    for reason in ["ad-hoc", "no write access", "translocated"] {
        check(!UpdateGate.decide(current: "0.3.26", latest: "0.3.27", isInstalling: false, error: reason).blocksIsland,
              "can't install (\(reason)): the island isn't blocked")
    }

    // MARK: Where updates may come from
    let url = { (s: String) in URL(string: s) }
    check(UpdateSecurity.isAllowedDownload(url("https://github.com/fufic123/mac-island/releases/download/v1/MacIsland.zip"))
          && UpdateSecurity.isAllowedDownload(url("https://objects.githubusercontent.com/github-production-release-asset/x"))
          && UpdateSecurity.isAllowedDownload(url("https://release-assets.githubusercontent.com/github-production-release-asset/x"))
          && UpdateSecurity.isAllowedDownload(url("https://GitHub.com/a")), "GitHub's download hosts are allowed")
    check(!UpdateSecurity.isAllowedDownload(url("http://github.com/fufic123/mac-island/releases/download/v1/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("ftp://github.com/x")), "a download not over https is refused")
    check(!UpdateSecurity.isAllowedDownload(url("https://example.com/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("https://raw.githubusercontent.com/x"))
          && !UpdateSecurity.isAllowedDownload(url("https://api.github.com/x")), "a download from another host is refused")
    check(!UpdateSecurity.isAllowedDownload(url("https://github.com.evil.com/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("https://evilgithub.com/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("https://evil.com/github.com/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("https://github.com@evil.com/MacIsland.zip"))
          && !UpdateSecurity.isAllowedDownload(url("https://objects.githubusercontent.com.evil.com/x")),
          "lookalike hosts are refused")
    check(!UpdateSecurity.isAllowedDownload(url("https://user:pw@github.com/x"))
          && !UpdateSecurity.isAllowedDownload(url("https://github.com:8443/x"))
          && !UpdateSecurity.isAllowedDownload(nil), "credentials, odd ports and a missing URL are refused")
    check(variant { $0["assets"] = [["name": "MacIsland.zip", "browser_download_url": "https://github.com.evil.com/MacIsland.zip"]] } == nil,
          "a release whose zip is off GitHub is ignored")
    check(variant { $0["html_url"] = "https://evil.com/download" }?.pageURL == ReleaseInfo.releasesPage,
          "a release page off GitHub falls back to the releases page")
    check(UpdateSecurity.isAllowedAPI(ReleaseInfo.latestAPI)
          && !UpdateSecurity.isAllowedAPI(url("http://api.github.com/repos/x"))
          && !UpdateSecurity.isAllowedAPI(url("https://api.github.com.evil.com/repos/x"))
          && !UpdateSecurity.isAllowedAPI(url("https://github.com/repos/x")), "only GitHub's API is asked for releases")

    // MARK: Whose signature an update must carry
    let pinned = UpdateSecurity.pinnedRequirement
    check(pinned == #"identifier "com.fufic123.macisland" and certificate leaf = H"b24f5b09908c5d569812c55bc090576e6b2fdb3e""#,
          "the pinned requirement is the bundle id and the release certificate")
    check(UpdateSecurity.signatureDecision(for: .certificate(designatedRequirement: pinned)) == .verify(requirements: [pinned]),
          "a release build checks the update against the pinned requirement")
    check(UpdateSecurity.signatureDecision(for: .certificate(designatedRequirement: "identifier \"x\""))
          == .verify(requirements: ["identifier \"x\"", pinned]), "another certificate's build needs its own and the pinned one")
    func refuses(_ s: UpdateSecurity.RunningSignature) -> Bool {
        if case .refuse = UpdateSecurity.signatureDecision(for: s) { return true }
        return false
    }
    check(refuses(.adHoc), "an ad-hoc build refuses to install by itself")
    check(refuses(.unreadable(status: -67062)), "a build whose signature can't be read refuses, not treated as ad-hoc")
    check(refuses(.certificate(designatedRequirement: nil)) && refuses(.certificate(designatedRequirement: "")),
          "a missing designated requirement refuses")
    if case .refuse(let reason) = UpdateSecurity.signatureDecision(for: .adHoc) {
        let gate = UpdateGate.decide(current: "0.3.23", latest: "0.3.24", isInstalling: false, error: reason)
        check(gate == .available(version: "0.3.24") && !gate.blocksIsland,
              "a refused install offers the download without holding the island")
    }

    // MARK: Install order
    check(UpdateStep.isSafe(UpdateStep.plan), "the install plan checks everything before un-quarantining")
    let plan = UpdateStep.plan
    let q = plan.firstIndex(of: .removeQuarantine)!
    check([UpdateStep.checkBundleIdentifier, .checkVersion, .checkSignature].allSatisfy { plan.firstIndex(of: $0)! < q },
          "bundle id, version and signature are checked before the quarantine flag comes off")
    func moved(_ step: UpdateStep, before other: UpdateStep) -> [UpdateStep] {
        var p = plan.filter { $0 != step }
        p.insert(step, at: p.firstIndex(of: other)!)
        return p
    }
    check(!UpdateStep.isSafe(moved(.removeQuarantine, before: .checkSignature))
          && !UpdateStep.isSafe(moved(.removeQuarantine, before: .checkBundleIdentifier))
          && !UpdateStep.isSafe(moved(.removeQuarantine, before: .unzip)), "un-quarantining before a check is unsafe")
    check(!UpdateStep.isSafe(plan.filter { $0 != .checkSignature }) && !UpdateStep.isSafe(plan.filter { $0 != .checkVersion }),
          "a plan missing a check is unsafe")
    check(!UpdateStep.isSafe(moved(.stage, before: .checkSignature)) && !UpdateStep.isSafe(moved(.swap, before: .removeQuarantine)),
          "staging or swapping before the checks is unsafe")
    check(!UpdateStep.isSafe(plan + [.checkSignature]) && !UpdateStep.isSafe([]), "duplicate or empty plans are unsafe")

    // MARK: How often
    check(UpdateSchedule.interval == 6 * 60 * 60, "updates are checked every 6 hours")
    check(UpdateSchedule.delay(lastCheckSucceeded: nil) <= 60, "the first check runs right after launch")
    check(UpdateSchedule.delay(lastCheckSucceeded: true) == UpdateSchedule.interval, "after a check, the next waits the interval")
    let retry = UpdateSchedule.delay(lastCheckSucceeded: false)
    check(retry > 60 && retry < UpdateSchedule.interval, "a failed check retries sooner, without hammering GitHub")
}
