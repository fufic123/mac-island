// The hooks and status line need jq. The app bundles one and installs it to ~/.mac-island/bin/jq,
// and the scripts look there first, so they work on a Mac without jq (macOS 14, no Homebrew) and
// whatever PATH Claude Code runs with. Runs the real scripts in a throwaway HOME with no jq on PATH.
import Foundation
import IslandCore

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func repoFile(_ path: String) -> String {
    (try? String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

private func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

func runJQChecks() {
    // MARK: Every jq call goes through the resolved one
    let hook = repoFile("scripts/island-hook.sh"), status = repoFile("scripts/island-statusline.sh")
    let installer = repoFile("scripts/install-hooks.sh")
    check(!hook.isEmpty && !status.isEmpty && !installer.isEmpty, "jq: the scripts are readable from the checks")
    for (name, text) in [("island-hook.sh", hook), ("island-statusline.sh", status), ("install-hooks.sh", installer)] {
        let bare = ["| jq ", "$(jq ", "\njq "].reduce(0) { $0 + occurrences($1, in: text) }
        check(bare == 0 && text.contains("\"$JQ\""), "jq: \(name) never runs a bare jq from PATH, only the resolved one")
    }
    for (name, text) in [("island-hook.sh", hook), ("island-statusline.sh", status)] {
        let lookup = text.range(of: "JQ=\"$HOME/.mac-island/bin/jq\"")?.lowerBound
        let firstUse = text.range(of: "\"$JQ\" -")?.lowerBound
        check(lookup != nil && firstUse != nil && lookup! < firstUse!
              && text.contains("/usr/bin/jq /opt/homebrew/bin/jq /usr/local/bin/jq") && text.contains("[ -n \"$JQ\" ] || exit 0"),
              "jq: \(name) looks for the installed copy first, then PATH, macOS 15's and Homebrew's, and exits quietly without one")
    }

    // MARK: The app bundles it, signs it, and installs it for existing installs too
    let bundle = repoFile("scripts/bundle.sh"), checkBundle = repoFile("scripts/check-bundle.sh")
    let hooks = repoFile("Sources/MacIsland/Services/ClaudeHooks.swift")
    let signJQ = bundle.range(of: "codesign --force --sign \"${IDENTITY:--}\" \"$APP/Contents/Helpers/jq\"")?.lowerBound
    let signApp = bundle.range(of: "codesign --force --sign \"${IDENTITY:--}\" \"$APP\" ")?.lowerBound
    check(bundle.contains("lipo -create") && bundle.contains("JQ_SHA_ARM64=") && bundle.contains("JQ_SHA_AMD64=")
          && bundle.contains("shasum -a 256"),
          "jq: bundle.sh builds a universal jq from the official release, pinned by checksum")
    check(signJQ != nil && signApp != nil && signJQ! < signApp!, "jq: bundle.sh signs the bundled jq before sealing the app")
    check(checkBundle.contains("Contents/Helpers/jq") && checkBundle.contains("lipo -archs") && checkBundle.contains("no x86_64 slice") && checkBundle.contains("doesn't run"),
          "jq: check-bundle.sh fails a bundle without a universal, signed, working jq")
    check(hooks.contains("Contents/Helpers/jq") && hooks.contains("env[\"MAC_ISLAND_JQ\"]")
          && hooks.contains("hookScriptIsStale || jqIsStale") && hooks.contains("bundledJQ != nil ||"),
          "jq: the app hands its jq to the installer, counts on it, and reinstalls where it's missing")

    // MARK: The scripts themselves, in a throwaway HOME
    guard let realJQ = ["/usr/bin/jq", "/opt/homebrew/bin/jq", "/usr/local/bin/jq"]
        .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
        print("- jq: no jq on this Mac to stand in for the bundled one; script runs skipped")
        return
    }
    // A short HOME: the hook's socket path must fit in sockaddr_un.
    let home = "/tmp/mi-jq-\(getpid())"
    let fm = FileManager.default
    try? fm.removeItem(atPath: home)
    defer { try? fm.removeItem(atPath: home) }
    let dir = home + "/.mac-island"
    try? fm.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
    // PATH without any jq: only the tools the scripts use, linked one by one.
    let tools = home + "/tools"
    try? fm.createDirectory(atPath: tools, withIntermediateDirectories: true)
    for tool in ["mktemp", "nc", "stat", "cksum", "wc", "tr", "dirname", "xattr", "grep"] {
        try? fm.createSymbolicLink(atPath: "\(tools)/\(tool)", withDestinationPath: "/usr/bin/\(tool)")
    }
    let path = "\(tools):/bin"

    func run(_ script: String, _ args: [String] = [], input: String, env extra: [String: String] = [:]) -> (status: Int32, out: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [repo.appendingPathComponent(script).path] + args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env["PATH"] = path
        env["MAC_ISLAND_JQ"] = nil
        env.merge(extra) { _, new in new }
        process.environment = env
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: out, as: UTF8.self))
    }

    // The installer copies the jq it's handed and edits settings with it. The bundled one stands
    // in as a wrapper: macOS's own /usr/bin/jq is a platform binary that won't run once copied.
    let bundled = home + "/bundled-jq", broken = home + "/broken-jq"
    try? "#!/bin/bash\nexec \"\(realJQ)\" \"$@\"\n".write(toFile: bundled, atomically: true, encoding: .utf8)
    try? "#!/bin/bash\nexit 137\n".write(toFile: broken, atomically: true, encoding: .utf8)
    chmod(bundled, 0o755)
    chmod(broken, 0o755)
    let refused = run("scripts/install-hooks.sh", ["--copy"], input: "", env: ["MAC_ISLAND_JQ": broken])
    check(refused.status == 0 && !fm.fileExists(atPath: dir + "/bin/jq"),
          "jq: the installer doesn't keep a jq that won't run (and falls back to another)")
    let installed = run("scripts/install-hooks.sh", ["--copy"], input: "", env: ["MAC_ISLAND_JQ": bundled])
    let settings = (try? String(contentsOfFile: home + "/.claude/settings.json", encoding: .utf8)) ?? ""
    check(installed.status == 0 && fm.isExecutableFile(atPath: dir + "/bin/jq")
          && fm.contentsEqual(atPath: dir + "/bin/jq", andPath: bundled),
          "jq: the installer puts the app's jq in ~/.mac-island/bin, with no jq on PATH")
    check(settings.contains(".mac-island/statusline.sh") && settings.contains(".mac-island/hook.sh --await-reply"),
          "jq: the installer writes the hooks and status line using that jq")

    // Stand-in for the installed copy that notes it was used.
    let used = home + "/jq-used"
    try? "#!/bin/bash\n: > \"\(used)\"\nexec \"\(realJQ)\" \"$@\"\n".write(toFile: dir + "/bin/jq", atomically: true, encoding: .utf8)
    chmod(dir + "/bin/jq", 0o755)

    let now = Int(Date.now.timeIntervalSince1970)
    let sample = #"{"session_id":"s1","model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":37.5,"resets_at":\#(now + 3600)},"seven_day":{"used_percentage":12,"resets_at":\#(now + 86400)}}}"#
    let line = run("scripts/island-statusline.sh", input: sample)
    let limits = UsageLimits.load(from: URL(fileURLWithPath: dir + "/limits.json"))
    check(line.status == 0 && limits?.fiveHour?.usedPercent == 37.5 && limits?.sevenDay?.usedPercent == 12
          && fm.fileExists(atPath: used),
          "status line: saves the plan limits with the installed jq when none is on PATH")
    try? fm.removeItem(atPath: dir + "/limits.json")
    _ = run("scripts/island-statusline.sh", input: #"{"session_id":"s1"}"#)
    let marker = UsageLimits.load(from: URL(fileURLWithPath: dir + "/limits.json"))
    check(marker != nil && marker?.fiveHour == nil && marker?.sevenDay == nil,
          "status line: no rate_limits in the input writes an empty marker, not limits")
    _ = run("scripts/island-statusline.sh", input: sample)
    _ = run("scripts/island-statusline.sh", input: #"{"session_id":"s2"}"#)
    check(UsageLimits.load(from: URL(fileURLWithPath: dir + "/limits.json"))?.fiveHour?.usedPercent == 37.5,
          "status line: a session without rate_limits keeps the saved limits")
    try? #"{"type":"command","command":"printf 'mine:'; cat"}"#.write(toFile: dir + "/statusline-original.json", atomically: true, encoding: .utf8)
    let chained = run("scripts/island-statusline.sh", input: #"{"x":1}"#)
    check(chained.status == 0 && chained.out == #"mine:{"x":1}"#, "status line: the user's own status line still runs and shows")

    // The hook delivers its envelope with the installed jq.
    try? fm.removeItem(atPath: used)
    final class Box: @unchecked Sendable { var envelope: HookEnvelope? }
    let box = Box()
    let server = HookServer(path: dir + "/island.sock") { envelope, _ in box.envelope = envelope }
    if (try? server.start()) != nil {
        let sent = run("scripts/island-hook.sh", input: #"{"hook_event_name":"Notification","session_id":"jq1","cwd":"/tmp"}"#)
        let deadline = Date.now.addingTimeInterval(3)
        while box.envelope == nil && Date.now < deadline { usleep(20_000) }
        server.stop()
        check(sent.status == 0 && box.envelope?.payload.sessionId == "jq1" && fm.fileExists(atPath: used),
              "hook: delivers its event with the installed jq when none is on PATH")
    } else {
        check(false, "hook: test socket starts")
    }
}
