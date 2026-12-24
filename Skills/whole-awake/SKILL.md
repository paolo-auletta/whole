---
name: whole-awake
description: Controls this Mac's Keep Awake with Whole, the same control shown in the menu bar, and reports whether it is on and when it ends. Read this skill before running anything, since it says which commands to run and how to read their replies. Use when the user asks "keep my Mac awake for 3 hours", "keep it awake with the lid closed while I'm away", "stop keeping it awake", "is keep awake on?", or wants to change an existing Keep Awake run. Not for general questions about sleep settings or Energy Saver, explaining what caffeinate does, debugging the user's own code, or keeping a specific app's screen on.
license: MIT
---

# Whole: keep the Mac awake

Whole is a menu bar app on this Mac. Its `whole` command controls the same Keep Awake the user sees, so changes stay
in sync. Use it for these requests. Don't substitute `caffeinate`, `pmset`, or another sleep control.

## 1. Choose the action

For "is it on?", read the state:

```sh
whole awake --json
```

For "stop keeping it awake", stop it, however it was started. Already off is harmless:

```sh
whole awake stop --json
```

To start or change it, first get the length. If the user gave none, ask, for example "For how long: 1 hour, 3 hours,
or until you stop it?" Wait for the answer. Never silently choose indefinitely. Use exactly one of `--for <length>`
or `--indefinitely`, the latter only when the user asks for until stopped. Lengths are in minutes or hours, from one minute to one week;
`45`, `45m`, `2h`, `1.5h` and `1h30m` are accepted. Ask for a supported length if theirs is outside that range.

Read `whole awake --json` before starting. If `data.state` is already `on`, a new start replaces the running one. In
your reply, say both things it replaced: the length, which now counts from now and doesn't add time to the old end, and
the lid choice, which becomes whatever this start asked for (say so when that turned a lid hold off). Then run the
requested start, for example:

```sh
whole awake start --for 3h --json
whole awake start --for 3h --lid-closed --json
whole awake start --indefinitely --json
```

Choose one command. Add `--lid-closed` only when the user asks to keep the Mac awake with its lid closed, including
while away with the lid closed. Being away alone doesn't request it. Leaving the flag out replaces a previous lid
hold with normal lid sleep.

Run with your normal command tool, from any directory. If Whole isn't running, the command starts it in the
background, which can take a few seconds. Don't run `whole --help` or unrelated commands first.

If `whole` isn't on PATH, use `/Applications/Whole.app/Contents/Helpers/whole` with the same arguments. If that isn't
there either, say "I couldn't find the `whole` command on PATH or in /Applications/Whole.app." and stop.

## 2. Read the reply

All three commands return the same JSON shape. Check `schema` first. Anything but `whole/v1`: say the reply wasn't
understood and stop. Then check `ok`.

**`ok: true`:** read `data`. A `null` or missing value isn't zero; don't guess it. If `state` is unfamiliar or missing,
say Whole couldn't tell whether Keep Awake is on and stop.

| Field | What to say |
|---|---|
| `state` | `on`: Keep Awake is on. `off`: it's off, including after a stop. Don't claim a start or stop succeeded unless the returned state says so. |
| `endsAt` | The end time, in RFC 3339 UTC. Convert it to the user's local time, including the date if needed. Don't present UTC as local time. |
| `remainingSeconds` | Seconds left in this snapshot. Use it for an approximate time left. If `endsAt` is missing, derive a local end time only with a current clock reading and a known local time zone; otherwise report just the time left. |
| `duration` | `indefinitely` while `on`: say "until stopped". A null end time alone doesn't prove an indefinite run. |
| `lidClosed.requested` | Whether lid-closed operation was requested. Report the lid result when requested or when the user asks about it. |

For `lidClosed.state`, use these meanings. `state: on` alone doesn't mean the Mac stays awake with the lid closed.

| Value | What it means |
|---|---|
| `holding` | The Mac stays awake with the lid closed. |
| `starting` | The helper hasn't answered yet. Don't promise the lid hold. Read `whole awake --json` once more after a few seconds; if still starting, say it isn't confirmed. |
| `needs-approval` | The Mac still sleeps when the lid closes. Ask the user to allow Whole's helper in System Settings › General › Login Items & Extensions, then to open Whole's menu bar popover on its Awake tab, which retries the hold without restarting the run. Then read the state again; claim the lid hold only once it says `holding`. |
| `unavailable` | Whole couldn't reach the lid helper, or this version of Whole doesn't include one. Don't promise the Mac will stay awake with the lid closed: tell the user to keep the lid open. Don't retry or reach for another tool. |
| `low-battery` | On battery at or below 10%, Whole released the lid hold so the closed Mac can sleep. Tell the user to connect power; read the state again before claiming the hold resumed. |
| `off` | No lid hold is active. Closing the lid can sleep the Mac. |
| Anything else, null or missing | Treat it as unavailable: don't promise a lid hold, tell the user to keep the lid open, and don't retry. |

**`ok: false`:** read `error.code`, `message` and any `hint`.

- `ipc-permission-denied`, or `app-launch-failed` inside a sandbox: the request never reached Whole, so nothing
  changed. Run the same command with the same arguments again outside the sandbox, through your normal permission
  request. If you can't, say it couldn't run here and ask the user to run it in their own terminal. Don't try
  workarounds, `sudo`, socket probing or permission changes.
- `app-launch-failed` outside a sandbox: pass on the hint to open Whole once from Finder.
- `awake-failed`: macOS refused to keep the Mac awake. Say so; don't claim it started or switch to another tool.
- `usage`, exit 64: correct the arguments to match the user's request; ask if their length is unclear. Never drop
  the duration flag to get past the error.
- `timeout`: retry a status read once. For a start or stop, read `whole awake --json` once to see what happened;
  don't blindly repeat the change, since a repeated start resets the timer.
- Any other code: tell the user what went wrong in a sentence, with the hint if there is one. Don't retry in a loop.

Exit 0 means the request succeeded, not that a lid hold is active; always read the fields. Exit 1 is an operational
failure. If the tool itself denies the command or you got no Whole reply, say "I couldn't get a reply from Whole in
this session. Run the same command in Terminal to check." Give that exact command. Don't name a cause or claim a
change. Never give readings you didn't get.

## 3. Answer

Lead with the returned state and, while on, the local end time or "until stopped". Mention a replaced run and any
lid limitation that matters. Say how to stop it: ask to stop, use Whole's Awake section in the menu bar, or run
`whole awake stop`. Text is enough here: draw a picture (`../whole/visuals.md`, in the `whole` skill beside this one)
only when the user asks to see it.

Keep Awake prevents idle sleep of the Mac and its display. Choosing Sleep from the Apple menu still sleeps it;
closing the lid does too unless `lidClosed.state` is `holding`. Quitting Whole ends Keep Awake. Don't promise that
the user's download or other work will finish just because Keep Awake is on.
