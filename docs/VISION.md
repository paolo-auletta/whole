# Whole product direction

Whole is a native macOS menu bar utility for understanding a Mac and acting on what it reports. A single running app serves people and their agents. It targets macOS 26 and later and is licensed under the MIT License.

## Scope

| Area | What belongs here |
| --- | --- |
| Monitor | CPU, GPU, memory, temperatures, disk usage, trends and the apps consuming resources |
| Network | Live rates, per-app usage, sequential speed testing and CLI connection diagnosis |
| Disk | Saved scans, folder analysis, list and sunburst navigation, Safe Quick Clean and agent investigation |
| Tools | Keep Awake with an optional lid hold, Speed Test and interactive Quick Capture |
| Agents | Generic prompts for a chosen agent, four bundled skills and a versioned CLI |

One ring opens a popover. Activity chips can show disk progress, speed and time remaining. The main window has Disk, Agents, Tools and Settings. Detailed layout and interaction rules live in the [design system](design/README.md).

## Principles

1. Give each tool a clear job. Start with a useful reading and reveal detail on demand.
2. Keep idle work small. Use the shared clock, keep expensive reads on demand and show missing readings honestly.
3. Keep permissions with the app. Launch through LaunchServices. Only the lid helper runs as root.
4. Provide scriptable actions through the [CLI](CLI.md) with JSON output. Screen selection and capture stay interactive.
5. Keep the rules and safety boundaries inspectable. Read the [architecture](STACK.md) before extending them.

## Cleaning and agents

Whole can permanently remove reviewed, regenerable Safe items after plan validation. Review and Trash entries remain informational.
A cleanup estimate is separate from the measured change in free space.

**Ask your agent** copies a generic request. Beside a folder it asks about that folder, with its path. The user decides where to paste it. Supervised asks for an offer and waits for agreement.
Full access asks the agent to proceed independently, including emptying the Trash, and ask about uncertain items.
The choice affects only the cleanup prompt. An agent’s own tools operate outside Whole’s engine and receipts.
See [agent cleanup](CLI.md#agent-cleanup-workflow) and [the shipped rules](../Skills/whole-clean/SKILL.md).

## Decisions to preserve

- Keep the menu bar quiet. Live numeric labels belong in the popover. Activity chips are configurable.
- The speed test uses sequential `networkQuality`. Show download, upload and idle latency. Do not infer responsiveness.
- Diagnosis avoids local destinations and direct router probes. Keep the Wi-Fi name and public IP opt-in.
- Quick Capture uses a configurable shortcut. The default is ⌃⇧⌘O. Keep screen selection interactive.
- Defer subscription usage, window switching, screen warmth and an uninstaller until their scope is agreed.

## Distribution

The personal installation uses a stable team signature. The [website](https://whole.paolo.sh/) demonstrates the app with sample data.
Public releases install with one command and are signed with Whole's own certificate, without a Developer ID or notarization ([how](STACK.md#public-releases)). The download leaves out the lid helper. A Homebrew tap may follow. See [roadmap](ROADMAP.md) and [ideas](IDEAS.md).
