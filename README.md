<p align="center">
  <img src="assets/icon.svg" width="72" height="72" alt="">
</p>

<h1 align="center">Whole</h1>

<p align="center">
  <strong>Fixing a hole lot on your Mac.</strong><br>
  See what’s using your Mac, free up disk space and keep it awake, from one menu bar icon.<br>
  Your coding agent can use it too.
</p>

<p align="center">
  <a href="https://whole.paolo.sh/"><strong>Website and live demo</strong></a> ·
  <a href="docs/CLI.md">CLI</a> ·
  <a href="docs/README.md">Docs</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.webp">
    <img src="assets/hero-light.webp" width="1020" alt="Whole’s menu bar popover with CPU, RAM and GPU gauges, over its main window showing disk space by folder">
  </picture>
</p>

Whole is a native menu bar app with a command-line tool. Both read the same running app, so you and your agent see the
same numbers and go through the same safety checks.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/paolo-auletta/whole/main/install.sh | bash
```

Or [download the DMG](https://whole.paolo.sh/download) and drag Whole to Applications. It has the app
alone: the command also adds the `whole` command and the agent skills.

Needs a Mac with Apple silicon and macOS 26 or later. Run it again to update. [The script](install.sh) checks that the
app was signed with Whole’s own certificate, installs it without `sudo`, and links the `whole` command and the agent
skills (Claude Code, Codex, Gemini CLI, Grok and Cursor). Whole then opens on a short setup: your tools, their permissions and the look.

> **Early release.** Whole isn’t notarized by Apple, so macOS stops the DMG’s copy the first time: click Done, then
> **Open Anyway** in System Settings → Privacy & Security. The command above skips that. The screenshots and the website
> use sample data.

Starting with 0.1.1, opening the window or menu bar panel checks GitHub for a release once a day. Failed checks
can retry after an hour. **Update** shows what changed and who contributed. Confirm to download, verify and restart
Whole, which ends any Keep Awake session. **Not Now** hides that version and brings Quick Clean back.
Use the bottom-right button in **Settings** to revisit a dismissed version or check for updates. You can also use **Whole → Check for Updates…**, or turn off **Automatically Check for Updates**.
If you have 0.1.0, run the install command again or download the new DMG once.

To uninstall, quit Whole, then delete `Whole.app` from Applications and `~/.local/bin/whole`. The skills are links named
`whole…` in `~/.claude/skills` and `~/.agents/skills`.

## The toolkit

| Module | What it does today |
|---|---|
| **Monitor** | CPU, per-core load, GPU, memory pressure, temperatures, disk space, and three-minute trends |
| **Top apps** | The apps using the most memory, CPU, or GPU; quit one normally, after you confirm |
| **Network** | Live throughput, per-app traffic, sequential speed tests, Wi-Fi, DNS, VPN, proxy, firewall, and latency diagnosis |
| **Disk** | Fast `getattrlistbulk` scans, persistent analysis, categories, protected-root handling, list and sunburst views |
| **Quick Clean** | Permanently removes app and developer caches that are rebuilt when needed, from a reviewed list. Development builds only do a dry run |
| **Keep Awake** | Timed or indefinite wakefulness, plus an optional lid-closed hold through a narrowly scoped privileged helper |
| **Quick Capture** | A configurable global shortcut that copies selected on-screen text with ScreenCaptureKit and Vision OCR |

Heavy reads happen only when you open something, and a sensor that can’t be read shows as missing, never as zero.
**Ask your agent** copies a ready-made prompt for investigating your disk, or for cleaning it if you give full access in Settings.

## For agents

`whole` is a thin client of the running app. It sends one request over a local Unix socket and prints human-readable
output or a `whole/v1` JSON envelope. The app owns permissions, state, sensors, and guarded operations.

```sh
whole status --json             # live health, permissions, sampling, quick-capture state
whole sys stats --json          # CPU, cores, GPU, memory, temperatures, disk
whole sys consumers --json      # top resource consumers
whole net diagnose --json       # Wi-Fi, connection, DNS, VPN, proxy, firewall, latency
whole net speedtest --json      # explicit network test; the skill asks for consent first
whole disk --json               # saved overview without rescanning
whole disk rescan --json        # refresh that overview in the background
whole disk analyze ~ --json     # a fresh scan, with protected folders aggregated
whole clean plan --json         # preview candidates from reviewed rules
whole awake --json              # current Keep Awake state
```

Bundled [Agent Skills](Skills/) teach agents how to use the CLI:

- **`whole`** — Mac health, top consumers, and consent-based normal app quitting.
- **`whole-network`** — connection diagnosis and prioritized fixes, asking before a bandwidth-heavy speed test.
- **`whole-awake`** — start, stop and check the menu bar's Keep Awake, with an explicit length and optional lid hold.
- **`whole-clean`** — investigate storage and interpret Safe cleanup previews and receipts.

Quick Capture stays with you: agents can’t capture your screen through Whole.

## Architecture

![Whole architecture](docs/architecture.svg)

- **One process holds the permissions.** Full Disk Access belongs to the app, not to each terminal or agent.
- **Shared core.** WholeKit holds the logic and tests; the app adds the interface and one sampling clock.
- **Little data leaves the app.** Protected folders are only ever totals over the API, and network checks use fixed targets.
- **Usage sharing is off unless you turn it on.** Then a few anonymous counts go out once a day. Settings shows the whole message.
- **One small root helper.** It keeps the Mac awake with the lid closed, and does nothing else.
- **One way to delete.** Reviewed rules make a plan, every item is checked again, and a single guarded path removes it.
  Arbitrary paths are never accepted.

[Architecture in depth](docs/STACK.md)

## Build from source

Requires **Xcode 27.2** and [Mint](https://github.com/yonaskolb/Mint) (`brew install mint`).

```sh
make bootstrap   # pinned XcodeGen
make build       # Debug app
make test        # WholeKit + CLI tests
make gallery     # browse the Swift design system without starting another menu bar item
make run         # build and launch through LaunchServices
make ci          # tests, unsigned Debug/Release builds, formatting on a clean checkout
make ci CI_XCODE_VERSION=27.3  # same local checks on Xcode 27.3 (GitHub uses 27.2)
```

`make install` installs a signed Release build to `/Applications/Whole.app`, links `whole` into `~/.local/bin`, and
links the skills for the agents you use. Copy `Config/Signing.local.xcconfig.example` to
`Config/Signing.local.xcconfig` and set your team first. Unsigned and ad-hoc installs are refused so Full Disk Access
isn't reset on every build. See [acceptance](docs/research/ACCEPTANCE.md) for what is verified versus still pending.

## Learn more

[Product direction](docs/VISION.md) · [Roadmap](docs/ROADMAP.md) · [CLI and JSON reference](docs/CLI.md) ·
[Design system](docs/design/README.md) · [All documentation](docs/README.md)

## License

[MIT](LICENSE). There is no closed or paid edition. Third-party notices are in
[`App/Resources/Licenses`](App/Resources/Licenses) and in the files they apply to.
