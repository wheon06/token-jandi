# Release Notes

## 1.5.2 (Build 14)

Claude Code and Codex copy earlier usage into new log files in some cases, and newer Codex versions record usage in a new format. This version follows how the agents write their logs today, so past totals may go down.

- Claude Code copies earlier responses into a new log file when a session is resumed or forked. Token Jandi now recognizes these copies across all files by `(message.id, requestId)` and counts each response once.
- Codex starts a subagent's log with a copy of the parent's `token_count` events, stamped with the time of the copy. These are now matched to the original and counted once, on the original day.
- Added support for `token_usage_record`, which newer Codex versions write for every response, including some requests that `token_count` leaves out. Older logs are still read from `token_count`.
- Codex sometimes reports its limits without any window. The last known limits now stay visible when that happens.
- Claude Code sends no limits to the status line before the first response of a session. The last known limits now stay visible until new ones arrive. An already installed bridge script is updated the next time the Limits or Settings tab is opened.
- Limits older than an hour now show when they were reported.
- Settings now explains that Claude limits only update from Claude Code in a terminal; the desktop app has no status line.

## 1.5.1 (Build 13)

- Fixed the app showing up as `token-jandi` in Spotlight and the battery menu's "Using Significant Energy" list. The bundle is now built as `Token Jandi.app` (product name, `CFBundleName` and executable), matching the name on the App Store. The bundle identifier is unchanged, so usage data, the folder permission and the Claude limits bridge carry over. If you added the app to Login Items by hand, add it again after updating.

## 1.5.0 (Build 12)

- Tabs now follow the question being asked: **Usage** (how much was used), **Limits** (how much is left) and Settings. The popover reopens on the tab you were last looking at.
- The chart tab is gone; the usage tab switches between the heatmap, the daily chart and the monthly chart in place.
- The limits tab groups windows by agent and shows each agent's plan (for example "Max 5x" or "Team"). The Claude plan is read from the plan fields of `~/.claude.json`, the Codex plan from `plan_type` in its session logs; unrecognized values are not shown.
- `scripts/release.sh` now also submits the uploaded build for App Store review when an App Store Connect API key is configured.

## 1.4.1 (Build 11)

- Fixed Codex sessions that Codex compressed in place under `sessions/` (`*.jsonl.zst`) being counted only from the thread database estimate and attributed to the day the thread started. They are now decoded and counted exactly, like the ones in `archived_sessions/`.
- Decluttered the popover: the summary under today's usage is now three plain numbers (Last 7 days, Streak, Total), and the hint and helper sentences are gone. The heatmap shows today until a day is hovered, and the chart shows the latest bar until one is hovered.
- When the total includes Codex threads counted from the thread database, it is marked with a "+" (for example "1.2B+"); hovering it explains why.
- Simplified Settings: no section titles or row icons, and version, privacy policy and quit share one line. The local-data and Claude limits explanations moved into tooltips.
- Shortened the loading and empty states.
- Added `scripts/release.sh`, which ships one version to App Store Connect and GitHub, and a workflow that publishes the GitHub release from these notes.

## 1.4.0 (Build 10)

- Counted Codex sessions that Codex has archived (`archived_sessions/*.jsonl.zst`, decoded with zstd) and, for threads whose rollout file was deleted, their totals from Codex's thread database (`state_<n>.sqlite`). Those database-only threads are attributed to the day the thread started and flagged in the app as a possible undercount.
- Fixed Claude Code tokens being counted roughly twice: every content block of an assistant message repeats the same usage, so responses are now counted once per `(message.id, requestId)`.
- Included Claude Code subagent logs (`projects/<project>/<session>/subagents/*.jsonl`) in all totals.
- Added Claude 5h / 7d limit cards (and the Claude apps gateway spend limit). Claude Code reports its limits only to the status line, so a switch in Settings › Claude limits installs a small bridge script and points `statusLine` in `~/.claude/settings.json` at it, keeping the previous status line running and a backup of the file; turning it off restores the previous setting. The folder permission is now read-write for this; users who picked their folder with an older version are asked to pick it again the first time they turn the switch on. Pro / Max plans only.
- Codex limit cards now derive their title from the reported window (for example "7d limit" for a 10080-minute window) instead of assuming 5h / 7d, and show "reset" once the window has rolled over.
- Skipped repeated Codex `token_count` events that carry no new request.
- Sandboxed builds now read the bookmarked folder on launch, so the menu bar shows usage before the popover is opened for the first time; the folder picker opens in the real home folder.
- Re-selecting the data folder reloads immediately.
- Refreshes only re-parse log files whose size or modification time changed.
- "Today" rolls over at midnight even with auto refresh off, and the streak keeps counting until today's first usage arrives.
- Monthly chart now sums whole calendar months; "This week" was renamed to "Last 7 days" to match what it shows.
- Localized strings now live only in `Localizable.strings`; added unit tests and a CI workflow.

## 1.2.0 (Build 7)

- Improved Codex token accuracy by using full turn totals.
- Added Codex 5-hour and 7-day limit usage cards with reset times.
- Added a notice that usage is based on local files from the current Mac, so multi-device account usage may be incomplete.
- Fixed an unsupported SF Symbol used in the empty state.
