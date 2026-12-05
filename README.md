<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Mac Island icon">
</p>

<h1 align="center">Mac Island</h1>

<p align="center">
  A Dynamic Island for the MacBook notch that shows what your Claude Code sessions, Claude Desktop chats and scheduled Claude jobs are doing.<br>
  Hover the notch to see every session, answer permission prompts, reply to Claude and read job reports without leaving what you're doing.
</p>

<p align="center">
  <a href="https://github.com/fufic123/mac-island/releases/latest/download/MacIsland.dmg">
    <img src="https://img.shields.io/badge/Download%20for%20macOS-B18CFF?style=for-the-badge&logoColor=white" height="44" alt="Download for macOS">
  </a>
</p>

---

<p align="center">
  <img src="assets/screenshots/feature-tree.png" width="600" alt="The island opened over the notch: Code sessions with their subagents, background jobs and PRs as a tree">
</p>

## What it shows

Collapsed, the island answers one question: are you needed? The light around the notch and the circles beside it say it at a glance:

| Light | Meaning |
|---|---|
| Amber | A session needs you: a permission prompt or a question |
| Emerald | Claude is working (the badge counts running subagents) |
| Amethyst | A session finished and you haven't opened it yet |
| Off | Everything is idle |

Left of the notch is the status glyph, right of it the number of active sessions. While you have recurring Claude jobs, one clock sits further left, lit like the Jobs page:

<table>
  <tr>
    <td width="33%"><img src="assets/screenshots/compact-jobs-running.png" alt="Collapsed island with an emerald clock: a job run is under way"></td>
    <td width="33%"><img src="assets/screenshots/compact-jobs-blocked.png" alt="Collapsed island with an amber clock: a job run needs you"></td>
    <td width="33%"><img src="assets/screenshots/compact-jobs-unread-bright.png" alt="Collapsed island with an amethyst clock: a finished run's report is unread"></td>
  </tr>
  <tr>
    <td><b>Emerald</b>: a run is under way.</td>
    <td><b>Amber</b>: a run needs you.</td>
    <td><b>Amethyst, blinking slowly</b>: a run finished and its report is unread (steady with Reduce Motion). Click the clock to read it; otherwise it opens the Jobs page.</td>
  </tr>
</table>

## Features

Screenshots of the island itself, drawn offscreen by `MacIsland --render-screenshots <folder>` with sample data.

### Sessions

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/feature-sessions.png" alt="Session list with running subagents and plan limits"></td>
    <td width="50%"><img src="assets/screenshots/feature-permission.png" alt="Permission prompt with Deny, Allow and Always allow"></td>
  </tr>
  <tr>
    <td><b>Every session in one list.</b> What each one is doing, how long it has been at it, and its subagents, nested under the agent that started them. Rows keep the order they started in, so the list doesn't jump. A session whose subagents are still running stays active even after its own turn ends. Idle sessions fold into one row, always last.</td>
    <td><b>Answer permission prompts.</b> The full command, the folder and Claude's reason, then Deny, Allow or Always allow (the whole rule is always shown).</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-done.png" alt="Done announcement under the notch"></td>
    <td><img src="assets/screenshots/feature-reply.png" alt="Session detail with a reply field"></td>
  </tr>
  <tr>
    <td><b>Done announcements.</b> Claude's closing line drops down from the notch when a turn ends; click it to read the whole reply.</td>
    <td><b>Reply from the island.</b> Read Claude's last message and answer it; the reply lands in the same session.</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-queued.png" alt="A message queued until Claude finishes"></td>
    <td><img src="assets/screenshots/feature-open.png" alt="Open button with its tooltip"></td>
  </tr>
  <tr>
    <td><b>Message a busy session.</b> Write while Claude is still working: the message waits and is sent the moment it finishes. Cancel it with ✕.</td>
    <td><b>Jump to the chat.</b> The terminal button (or a click on the title or message) opens the session in Terminal, iTerm2, VS Code and others, or in Claude Desktop. If there is nothing left to open, the island says "Can't open" instead of ignoring the click.</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-remove.png" alt="A hovered session with its ✕ button"></td>
    <td><img src="assets/screenshots/feature-remove-confirm.png" alt="The row slid aside to show a Remove button"></td>
  </tr>
  <tr>
    <td><b>Remove a row.</b> Hover a session, job, chat or Cowork row and click its ✕ (or right-click it and choose Remove)…</td>
    <td>…and the row slides aside to show <b>Remove</b>. A removed row comes back if it starts new work.</td>
  </tr>
</table>

### Claude jobs

Recurring scheduled tasks from Claude Desktop (Code tab), Cowork and Claude Code crons, each with a badge for where it comes from.

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/feature-jobs.png" alt="Jobs page: week strip, Running now, folded Upcoming, Recent runs"></td>
    <td width="50%"><img src="assets/screenshots/feature-jobs-more.png" alt="Jobs page with Upcoming unfolded and shown in full"></td>
  </tr>
  <tr>
    <td><b>Jobs page.</b> A week strip on top (past results and upcoming runs per day), then Action required, Unread and Running now, Upcoming folded into one row, and Recent runs, the latest one of each job.</td>
    <td><b>Upcoming and Show more.</b> Unfold Upcoming to see every job's schedule, last run and next run (paused ones dimmed); long lists end in Show more / Show less.</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-job-report.png" alt="A finished run's report opened by the island"></td>
    <td><img src="assets/screenshots/feature-jobs-day.png" alt="A day picked in the week strip, listing its runs"></td>
  </tr>
  <tr>
    <td><b>Reports open themselves.</b> When a run finishes, the island opens on its response and stays until you close it; it counts as read once you click or scroll in it.</td>
    <td><b>Any day of the week.</b> Click a day in the week strip to see what ran, was skipped or is still to come that day.</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-job-detail.png" alt="A job's own panel with next and last runs"></td>
    <td><img src="assets/screenshots/feature-job-waiting.png" alt="A run waiting for you, with Answer in Claude Desktop"></td>
  </tr>
  <tr>
    <td><b>Job details.</b> Click a job for its schedule, next runs and last runs. The open button takes you to that exact job or run in its app: its page in Claude Desktop, or the Claude Code session a cron fires in.</td>
    <td><b>Runs that need you.</b> A run waiting for an answer lights amber and opens straight in Claude Desktop.</td>
  </tr>
</table>

### Pages

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/feature-pages.png" alt="The Desktop page with page dots and page names under the header"></td>
    <td width="50%"><img src="assets/screenshots/feature-update.png" alt="Update required: the island asks to install the new version"></td>
  </tr>
  <tr>
    <td><b>Pages.</b> Code (the tree, where the island opens), Desktop (Claude Desktop chats and Cowork) and Jobs. The page name and a short count sit beside the notch; under them, the page dots (amber where something needs you) and the neighbours' names. Click a dot or a name, or swipe with two fingers, to turn the page; turning never folds the island.</td>
    <td><b>Automatic updates.</b> A new release must be installed before the island is usable again. By default it downloads, checks the signature and restarts on the new version by itself; with automatic install off, click <b>Update now</b>.</td>
  </tr>
  <tr>
    <td><img src="assets/screenshots/feature-chats.png" alt="Claude Desktop chats with a Chat badge on the Desktop page: waiting for you, replying, read"></td>
    <td></td>
  </tr>
  <tr>
    <td><b>Claude Desktop chats.</b> Regular chats from Claude Desktop sit on the Desktop page beside Cowork, with a Chat badge: replying, waiting for you, or replied and unread. Click one to open it in Claude.</td>
    <td></td>
  </tr>
</table>

Also:

- **The tree.** On Code, each session carries its running subagents, its background agent jobs (`claude --bg`) with what they need, and the PRs they opened. Jobs without an open session go under "No parent"; Cowork sessions are on the Desktop page.
- **Claude Desktop.** Code sessions from Claude Desktop's Code tab show up too, under their chat titles. Desktop keeps them running, so ones idle longer than a set time (24 hours by default) are hidden until something happens in them again.
- **Esc and API errors.** A turn stopped with Esc, or by an API error, shows as stopped instead of running forever.
- **Sessions the hooks missed** (started before the island, or in a client without hooks) are found from Claude Code's transcripts.
- **Survives restarts.** Sessions, and a reply you can still send, carry over when the island restarts or updates. Sessions that were closed in the meantime are dropped instead of lingering.
- **Background jobs by real activity.** A background agent job's age and time come from when it last did something, not when it was created.
- **Plan limits.** How much of your Claude plan's 5-hour and weekly limits is used and when each resets, under the session list. Read from Claude Code's status line on this Mac; a status line you already had keeps working.
- **Cost.** What each conversation and all of today's cost at API prices (off by default).
- **Stays out of the way.** Only the island itself takes clicks, and everything clickable (links in responses too) shows the pointing-hand cursor; the rest of the screen under its window works as usual. One copy runs at a time.

### Settings

Mac Island runs in the background: no Dock icon and not in ⌘-Tab. Its menu (About, Check for Updates…, Settings…, Connect to Claude Code…, Quit) is under the menu bar icon. Open **Settings…** from there, with ⌘, or by opening the app again. The window opens at a normal size, with tabs at the top, and each tab scrolls.

- **General:** Crystal or Liquid Glass; open at login.
- **Island:** hide, collapse or show idle sessions; hide Desktop chats idle longer than 1 hour, 8 hours, 24 hours, 3 days or never; how long the purple light stays on; plan limits; cost.
- **Sessions:** find sessions the hooks missed; reconnect hooks; background agent jobs in the tree; Cowork sessions; Claude Desktop chats.
- **Jobs:** open job reports automatically; show upcoming jobs, and whether they start expanded; show recent runs and how many; a switch per source (Claude Desktop scheduled tasks, Cowork scheduled tasks, Claude Code crons).
- **About:** the version; install updates automatically; Check for Updates….

<details>
<summary>The Settings window</summary>
<p><img src="assets/screenshots/settings.png" width="460" alt="The Settings window"></p>
</details>

## Install

**Option 1, the button.**

<a href="https://github.com/fufic123/mac-island/releases/latest/download/MacIsland.dmg">
  <img src="https://img.shields.io/badge/Download%20for%20macOS-B18CFF?style=for-the-badge&logoColor=white" height="44" alt="Download for macOS">
</a>

Open `MacIsland.dmg` and drag Mac Island to Applications. The app isn't notarized, so the first launch shows "MacIsland Not Opened": click **Done** (not Move to Trash), open **System Settings → Privacy & Security** and click **Open Anyway**. That's needed once.

If Finder stops the drag with "an unexpected error occurred (error code -60008)", macOS couldn't get permission to write to Applications: your account isn't an administrator there, or an older Mac Island in Applications belongs to another account. Quit Mac Island, delete the old copy from Applications (or ask an administrator to), and drag again; or drag it to the Applications folder in your home folder instead.

**Option 2, one command.** Paste this into Terminal. It downloads the latest release to `/Applications` and opens it, without the Gatekeeper warning:

```sh
curl -fsSL https://raw.githubusercontent.com/fufic123/mac-island/main/scripts/install.sh | bash
```

On first launch Mac Island asks to connect to Claude Code. It adds hooks to `~/.claude/settings.json` (a backup is saved next to it) and starts itself at login. Sessions started after that show up in the island.

**Updates.** Mac Island checks GitHub for a new release every 6 hours (or now, from the menu bar icon's **Check for Updates…**). When one is out and can install itself, the island shows **Update required** instead of the sessions until it is installed. It downloads the release, checks it is this app signed by the same certificate, and restarts on the new version; your hooks, settings and permissions stay. With **Automatically install updates** off (Settings → About), it waits for you to click **Update now**. If an update can't install on your Mac (no write access, signature, network), the island stays usable and shows **Update available** with a **Download** link to the release page. Versions 0.3.23 and older don't update to this scheme by themselves; install 0.3.24 once more with either option above.

Requires a MacBook with a notch and macOS 14 or later. The app bundles `jq` for its Claude Code hooks (installed to `~/.mac-island/bin/jq`); running `scripts/install-hooks.sh` from a checkout uses the `jq` on your PATH (built into macOS 15 and later; `brew install jq` on 14).

## Build from source

Only the Xcode Command Line Tools are needed.

```sh
./scripts/install-app.sh      # build, install to /Applications, start at login
./scripts/install-hooks.sh    # connect Claude Code (copies the hook to ~/.mac-island; re-run after editing it)
```

`./scripts/install-app.sh --uninstall` and `./scripts/install-hooks.sh --uninstall` undo them. `./scripts/release.sh v0.1.0` builds the app and publishes it as a GitHub release.

## Project structure

```
Sources/
  IslandCore/            sessions and the Claude Code hook protocol, no UI (testable on its own)
    Models/              AgentSession, Subagent, statuses, ToolDescriber
    Hooks/               hook payloads, Unix socket server, permission replies
    Sessions/            SessionStore (folds hook events into sessions), transcript reading
    Jobs/                scheduled tasks, Cowork, Claude Code crons, background jobs, cron parser
  MacIsland/             the app
    App/                 entry point, app delegate, first-run setup
    Window/              notch panel, hover tracking, sticky space, notch geometry
    Services/            jumping to the session's terminal
    State/               IslandModel: what the island shows and how big it is
    UI/DesignSystem/     Crystal tokens, rim light, glyphs, buttons
    UI/Island/           root view, collapsed island, peeks
    UI/Panel/            pages, session tree, jobs page, permission, reply and report panels
    UI/Settings/         the Settings window
    UI/Support/          layout helpers
Checks/IslandCoreChecks/ behaviour checks for the core: swift run IslandCoreChecks
scripts/                 build, install, hooks, icon, signing, release
```

## How it works

Claude Code hooks send each event as JSON over a Unix socket (`~/.mac-island/island.sock`) to the app. Permission prompts keep the hook waiting until you choose in the island; a reply typed in the island is typed into the session's own terminal (tmux, iTerm2, Terminal.app, kitty, WezTerm, and VS Code and its forks through the bundled extension), so Claude gets it as your prompt. It's typed only after checking that the pane or tab is Claude's terminal with Claude in the foreground. A background Stop hook only tells the island when Claude is idle. When a reply can't be typed in (other terminals, or a check that fails), it's copied to the clipboard instead. Claude Desktop sessions (its Code tab, Cowork, chats) get no reply field at all, since there's no terminal to check: the island shows "Open in Claude", which opens that chat in the app. Their permission prompts are still answered in the island, through the hook. Jobs are polled from Claude's own files on this Mac (`~/.claude`, Claude Desktop's data, and each project's `.claude/scheduled_tasks.json`). The app doesn't look into folders behind a macOS privacy prompt (`~/Documents`, `~/Desktop`, …); for those projects the hook, which runs inside Claude Code, sends the crons file over the socket whenever it changed, and the app keeps the last copy per project. So a project there shows its crons after Claude Code's first hook event in it. Nothing is sent anywhere.

## License

[PolyForm Noncommercial 1.0.0](LICENSE). Free for personal, educational and other noncommercial use. Commercial use requires permission from the author.
