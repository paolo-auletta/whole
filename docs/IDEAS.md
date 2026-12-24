# Unscheduled ideas

See the [roadmap](ROADMAP.md) for active work and [vision](VISION.md) for the current scope.

## Longer-term ideas

- **Port & process finder.** "What's running on :3000?", then offer a normal quit for a verified app instance. Developers need this daily, and it fits
  agents very well (`whole ports --json`). *Monitor / Utilities*
- **Login items & background agents manager.** See and toggle what launches at startup (LaunchAgents,
  LaunchDaemons, login items, background task management). *Clean / Utilities*
- **Battery health & charge limit.** Cycle count, health, and charge capping. *Monitor / Utilities*
- **Clipboard history.** Searchable, private, with an exclusion list (password managers). *Utilities*
- **Smart break reminders.** Gently prompt people to look away from the screen, blink or adjust their posture. Count
  time away from the Mac as a break, and let people snooze the next reminder from the popover, alongside Awake.
  *Utilities*
- **Menu bar icon hiding.** Hide other apps' icons. Fitting, since Whole adds its own. *Utilities*
- **Window snapping.** Keyboard and drag tiling. *Utilities*
- **More Disk filters.** Extend the existing name and category filters with file type or size ranges.
- **Stale-scan check on open.** Whole persists the latest disk scan; periodically or when the window opens, run a
  lightweight top-level ("1st level") or volume-space check to detect whether disk usage has changed significantly
  since the saved scan, and suggest rescanning when it has. Keeps cached scans trustworthy without kicking off an
  unasked full walk. *Disk*

## Possible follow-ups

- **Extend Ask your agent beyond Disk.** From any warning in the app (disk 95%, hot CPU), copy a ready-made prompt
  or open the user's agent with the right skill preloaded.
- **Proactive alerts.** Notifications for disk below X GB, sustained thermal throttling, or a network drop, each
  with a one-click "investigate" action.
- **History & trends.** Lightweight local time series (disk growth per week, average temperatures, speed
  test history) so agents can answer "what changed?".
- **Large & duplicate file finder.** Duplicates, and a treemap of disk usage. *Clean*
- **Big files page.** A page of the largest files anywhere in the scan, flat, biggest first, with their folder. *Disk*
- **Speed test history + ISP report.** Track whether the connection holds what the ISP promises. *Network*
- **MCP server mode.** `whole mcp` exposes the same capabilities over MCP for agents that prefer tools to
  shell commands. Same core, third transport.
- **Command palette.** A global hotkey to run any Whole action.
- **Shortcuts / AppIntents.** Expose actions to Apple Shortcuts and Spotlight.
- **Smart keep-awake.** Stay awake while a given process runs (a build, an agent session, a download).
- **Agent session awareness.** Keep awake automatically while a coding agent is working, and show agent
  usage limits next to it. *Agents + Utilities*
- **Scheduled maintenance.** Weekly cache-clean plan prepared automatically, applied only after review.

## Parking lot (unsure)

- Fan control. Risky on Apple Silicon and of limited value.
- Memory "purge" or RAM cleaner. Mostly snake oil on modern macOS. Probably never.
