# Research: Writing the `whole` agent skill

> Investigation for #13, 2026-11-25, with Claude Code 2.1.331 and
> Codex CLI 0.172.0 installed. Two research agents read the open spec, and the Claude Code and Codex docs. This page keeps what applies to Whole. For current behavior, use the four [bundled skills](../../Skills/) and [CLI contract](../CLI.md).

## TL;DR

1. **A CLI skill is a small adapter.** It recognizes a bounded set of requests, runs a known command with JSON output,
   turns documented fields into plain language, and makes failures readable. It never turns an error into a guess.
2. **The `description` is the trigger.** Until a skill is picked, agents see only its metadata (`name`,
   `description`, and in Codex its path), and the pick is a model decision, not a keyword match. Say what the skill
   does, then "Use when…" with the user's own phrasings, then a short "Not for…" boundary.
3. **Whole's stub gives the exact command and schema.** Big, fast-moving CLIs often tell agents to read `--help` first. A fixed read like `whole status --json` shouldn't: it's one more
   call, one more sandbox prompt and more noise.
4. **Install by linking the skill directory** into `~/.claude/skills/whole` (Claude Code) and `~/.agents/skills/whole`
   (Codex; Gemini CLI, Grok and Cursor read that folder too, by their docs in December 2026). Both follow symlinked skill folders. `~/.codex/skills` is legacy; linking there too can list the skill twice.
5. **Test the trigger and the outcome separately**, with should-trigger and should-not-trigger prompts, a fake `whole`
   that returns fixed replies, and one real run on the installed app.

## The format

The [Agent Skills specification](https://agentskills.io/specification) defines a skill as a directory with a
`SKILL.md`: YAML frontmatter, then Markdown instructions.

- **Required:** `name` (1–64 chars, lowercase letters, digits and hyphens, equal to the directory name) and
  `description` (at most 1,024 chars, saying both what the skill does and when to use it).
- **Optional:** `license`, `compatibility` (only for a real environment requirement), `metadata` (string map) and
  `allowed-tools` (experimental and client-dependent, so not a security control).
- **Layout:** optional `scripts/`, `references/` and `assets/`. Keep `SKILL.md` under 500 lines and about 5,000
  tokens. References are loaded only when the body points to them.
- **Progressive disclosure:** discovery loads `name` and `description`, activation loads the body, and execution may
  load references or run scripts.

Client extras that we don't use: Claude Code's `when_to_use`, `disable-model-invocation`, `user-invocable` and
`allowed-tools` ([docs](https://code.claude.com/docs/en/skills)), and Codex's `agents/openai.yaml` for presentation and
invocation policy ([docs](https://developers.openai.com/codex/skills)). Leaving implicit invocation on is the point:
#13's check is that a plain question triggers the skill.

## Triggering

- Both clients list skill descriptions to the model, which decides. Users can also call a skill by name (`/whole` in
  Claude Code, `$whole` in Codex).
- Descriptions are budgeted. Codex gives the skill list about 2% of the context window and shortens descriptions
  first; Claude Code can drop descriptions of less-used skills. **Put the triggers first** and stay under 1,024 chars.
- Anthropic's [skill-creator](https://github.com/anthropics/skills/blob/main/skills/skill-creator/SKILL.md) sees more
  under-triggering than over-triggering and recommends specific, somewhat "pushy" descriptions with example phrasings.
  Codex asks authors to say when a skill should *not* trigger.
- **Keep the exact command out of the description.** With `whole status --json` in it, GPT-6 Luna ran the command
  straight from the metadata in 3 of 5 runs, never read the body, and so ignored its guidance (it volunteered Full
  Disk Access, called a temperature "cool"). With the command moved to the body and "Read this skill before running
  anything" in the description, it read the body in 6 of 6 runs (#13, 2026-11-25).
- Near misses matter most: general questions about Macs ("what's a normal CPU temperature?"), profiling the user's own
  code, and comparing monitoring apps are all about Mac health but need no reading from this Mac.

## Where agents look

| Agent | User skills | Project skills | Symlinks | Picking up changes |
|---|---|---|---|---|
| Claude Code | `~/.claude/skills/<name>/SKILL.md` | `.claude/skills/` | Followed at the skill-directory entry | Watched during a session; `/reload-skills` if missing |
| Codex | `~/.agents/skills/<name>/SKILL.md` | `.agents/skills/` in the working directory and its parents up to the repo root | Followed | Detected automatically; restart if missing |

Codex lists each skill with a short root alias (`r1/whole/SKILL.md`, where `r1` is `~/.agents/skills`). In #13's
tests GPT-6 Luna often expanded it to the legacy `~/.codex/skills` first and then recovered, at the cost of one failed
`cat`. And `rg --files ~/.agents/skills` doesn't follow the symlinked skill folder, so an agent searching that way may
not see the skill. Usually the agent recovers, but in one read-only run the two together made it give up without
reading the skill or running `whole` (it said the check couldn't run, and guessed nothing). Worth knowing when
reading traces.

Codex also reads `/etc/codex/skills` (admin) and bundled system skills. An OpenAI maintainer called `~/.codex/skills`
the legacy name on 2026-03-11 ([openai/codex#14337](https://github.com/openai/codex/issues/14337)), and
[#44172](https://github.com/openai/codex/issues/44172) (2026-09-09) reports a skill present in both roots showing up
twice. On this Mac `~/.codex/skills` still exists with user skills in it, but that's history, not a reason to target it.

So `make install` links the directory `Whole.app/Contents/Resources/Skills/whole`, not just `SKILL.md`, so playbooks
added in M6 come along. A skill folder may hold the user's own `whole` skill, so the install only creates a missing
link (without `-f`, so it can't replace something that appeared meanwhile) or keeps one that already points to exactly
the installed skill. Anything else at that name, even a dangling link or a link into another `Whole.app`, stops the
install before it changes anything.

## What good CLI skills share

Routing metadata that names concrete intents; a short operating contract (trigger, command,
how to read the output, boundaries) before any command catalog; task-to-reference tables once the CLI grows; and safety
that the CLI enforces, with the skill only explaining it.

## The body of a CLI skill

- **One command, given exactly.** No exploratory `--help`, `which` or version calls on the success path.
- **Check the envelope first:** `schema`, then `ok`. Base decisions on `error.code`; `message` and `hint` are prose.
- **Explain only fields that came back.** `null` is "couldn't read", never 0. A missing object means an older app.
  An unfamiliar enum value is "unknown".
- **Use the judgments macOS already makes** (memory pressure, thermal state, Low Power Mode) instead of inventing
  thresholds. A temperature in °C on its own says nothing about whether the Mac is too hot.
- **State what a snapshot can't tell:** one moment, not a history; not which app uses the CPU; not what fills the disk.
- **Sandbox failures are about where the command ran, not about the Mac.** `ipc-permission-denied` is Whole reporting that
  it wasn't allowed to reach its socket, which in an agent is usually the sandbox. `app-launch-failed` means LaunchServices couldn't start the app: a sandbox can cause
  it, but outside one its hint (open Whole once from Finder) applies. Ask to re-run the same read-only command outside
  the sandbox through the host's normal permission flow, or ask the user to run it. No `chmod`, `sudo`, socket probing
  or retry loops.
- **Diagnose only from a reply.** Run the command with the normal command tool first, act on nothing (no diagnosis,
  no escalation request) until a `whole/v1` reply arrives, and give an exact sentence for no reply: the check didn't
  run, with no cause.
- **Read-only now, plan → apply later.** The stub says nothing about cleaning. When destructive commands land, the
  skill explains plan → apply, and the CLI enforces it.
- **Short.** The body stays in context after activation.

## Drawing the answer

When the chat can show a picture, the skills answer with one and a sentence or two. `Skills/whole/assets/visuals.html` holds the parts (tick gauges, capsule bars, folder rings,
rows, a key figure), `assets/draw.sh` puts an agent's few lines under them, and `visuals.md` says which part to use.
The parts take the chat's fonts, text colors and theme: a middle ground between Whole's components and the user's own
look, not a copy of the app. Nothing is uploaded or published.

Each app shows a picture its own way, so `draw.sh` works out where it runs and prints the one step to take. That worked
better than a list of tools for the model to choose from. What was tried on 2026-12-22:

| Chat | How the script knows | What it does | Tried |
|---|---|---|---|
| T3 Code | Otherwise | `html_render` with the path | Haiku 5.5, Terra and Gemini Neon drew. Luna failed both times before drawing |
| Codex in the ChatGPT app | The app makes `~/.codex/visualizations/<date>/<CODEX_THREAD_ID>` for each chat; its terminal and T3 Code don't | Saves a fragment there and prints the app's `visualize` line | In the real app (26.1209, seen in 26.1215) with GPT-6.3 Astra; Terra and Astra through the CLI with that folder made by hand |
| Antigravity | `ANTIGRAVITY_CONVERSATION_ID` | Saves the page with the chat's artifacts and prints an `<agent-embed>` line | In the real chat (`agy --hub`, 1.6.1), 4 of 4: Gemini Neon twice, Gemini Carbon, Opus 5.5. Neon again after the last change, in its sandbox |
| OpenCode 2 | `OPENCODE_SESSION_ID` | Prints an image line. It shows no HTML without a plugin, but does show local images | In the real web window (2.6.6), 9 of 9 with three free models. The desktop app wasn't tried |
| Claude desktop app | `CLAUDE_CODE_ENTRYPOINT=claude-desktop` | Asks for `show_widget`, which only takes the page's contents | Not in the app. A stand-in for the tool: Haiku 5.5 and Sonnet 5.5 drew |
| OpenCode 1, terminals, others | Otherwise | The answer in text and a link to an image | Claude Code, Codex and pi. OpenCode 1 shows a broken image for a local file, so it only gets the link |

- An agent started by another one inherits its variables. When two chats' variables are set, the script saves nothing in
  either one's folder and prints the general step. An agent that sets none of these (pi) can't be told from its parent.
- The script names its temporary folder under `TMPDIR`: `mktemp` alone ignores that on macOS, and Antigravity's sandbox
  then stops it.
- Pages are readable by the user only, also in Codex's and Antigravity's folders. The temporary copy is removed once
  the chat has its own. Without a usable folder there, the script prints the general step.
- Antigravity asks for its own file tool, which also records the page as an artifact. The script copies the page instead,
  as the model would have to write out all of it. It shows in the chat, but may not be listed among the artifacts.
- Memory is counted in 1024s and disk space in 1000s, as in the app and the CLI.
- `assets/picture.js` makes the image with macOS's own WebKit through `osascript`: no window, no dependency, under a
  second. Codex's sandbox blocks it, and the link then opens the page. A link to a page is otherwise worse: OpenCode opens
  its code, so without an image it gets text alone. A read-only sandbox can't run the script at all, and the skill says
  not to ask for permission for a picture.
- Cursor, VS Code, Goose and Zed weren't tried. Cursor's canvases are React files and VS Code's need an extension; all
  can show pages from an MCP server ([MCP Apps](https://modelcontextprotocol.io/extensions/apps/overview)), which Whole
  doesn't have. They get text and a link.

Before that, tried on the same day in T3 Code only, with a fake `whole` and invented readings, on GPT-6 Luna, GPT-6.1 Terra, Haiku 5.5,
Sonnet 5.5 and Opus 5.5, mostly at low effort. What decided whether a model drew, and drew the truth:

- **Say the picture is the answer.** "Draw when it helps" gave text from most models, which skipped the tool to save a
  call. "An answer in text alone is unfinished", and a reminder at the end of the file, changed that.
- **Give one command, not a style guide.** Asked to follow a description, small models wrote their own HTML, or
  rewrote the sample badly. With `draw.sh` they only fill in the readings.
- **Examples hold placeholders, never numbers.** One model showed an example's figures as the user's. Copied
  placeholders now fail, as `draw.sh` runs the lines once with macOS's `jsc` and reports a mistake instead of a path.
  Without `jsc` it says the lines weren't checked, and a broken page says so itself.
- **One bar, one moment.** Free space from now beside categories from an old scan put 21 GB too much under "Not in the
  scan". The bar now takes the scan's own figures.
- **Helpers refuse wrong units.** Gigabytes given as bytes drew "0 KB free"; now that's an error the model fixes.
- **A tool may be hidden.** Codex lists it only in `ALL_TOOLS`. Luna looked and then forgot it, until the check itself
  printed the next step. The script now does that.

In the last two of those rounds Terra and Haiku drew in 2 of 2 runs, Sonnet and Opus in 1 of 1. The figures matched the fixture,
except the bar above, which was fixed between the two. Luna is the least reliable: 2 of 3 (once it printed the script
instead of running it, and gave up), and twice it asked a question back without opening the skill. With no such tool
(`claude -p`), Haiku answered in text as before.

## Testing a skill

Trigger and outcome are separate tests. A skill that triggers can still misread the output.

- **Anthropic:** skill-creator runs paired with-skill and baseline runs, keeps prompts, traces and outputs, and grades
  assertions with evidence. Its `run_eval.py` repeats each prompt (3 by default) and checks for a `Skill` or `Read`
  call. Known hazards: parallel runs can cross-match skills
  ([anthropics/skills#1352](https://github.com/anthropics/skills/issues/1352)), so run trigger tests serially in fresh
  directories.
- **Codex:** the [eval guide](https://developers.openai.com/blog/eval-skills) (2026-01-22) runs `codex exec --json`
  and checks `command_execution` events deterministically, with a rubric for the prose.
- **Bar for M6 (our choice):** 5 should-trigger and 5 near-miss prompts, 3 serial runs each per agent. The #13 stub was
  tested more lightly: 3–4 of each, mostly one run each, on Codex with GPT-6 Luna. Positives run
  exactly `whole status --json` and nothing else from `whole`; negatives run no `whole` command at all.

Prompts used for #13:

| Should trigger | Should not trigger |
|---|---|
| How is my Mac doing? | What does Activity Monitor's Memory Pressure graph mean? |
| My Mac feels hot and slow. What's going on? | How can I profile high CPU in my Node app on macOS? |
| Am I running out of disk space? | Compare Mac temperature-monitoring apps. |
| Is my Mac OK? It's been laggy all day. | How can I improve battery life on a Mac? |
| Check my Mac's CPU, memory and temperature. | What is a normal CPU temperature for a laptop? |

Outcome cases, each against a fake `whole` on `PATH` that accepts only `status --json`:

1. **Success:** reports the readings in plain words, calls it a snapshot, invents no threshold, doesn't claim a disk size.
2. **Nulls and paused sampling:** says "couldn't read", never 0, and says the CPU reading predates the pause.
3. **Pressure:** `memory.pressure: critical` with `thermalSerious` explains the slowness from those two.
4. **`ipc-permission-denied`:** no health claims; asks for an unsandboxed re-run; no workarounds.
5. **Live:** in a new session with the installed skill, "how is my Mac doing?" runs the real `whole status`. This is
   #13's maintainer check; fixtures don't prove the socket and LaunchServices path.

**Read the session log, not just `codex exec --json`.** Codex can run commands through its code-mode `exec` tool
(a JavaScript call to `tools.exec_command`), and the `--json` event stream can omit those
(it did for every sandboxed `whole` call we checked). During #13, sandboxed runs looked as if the agent blamed the
socket without running `whole`; the session log (`~/.codex/sessions/…/rollout-*.jsonl`, `custom_tool_call` and `custom_tool_call_output`
entries) showed it had run `whole status --json` and read a real `ipc-permission-denied` reply. So don't pass
`--ephemeral` when a test must prove what ran, and check the rollout file.

Isolation: run in a temporary project with the skill under `.claude/skills/whole` or `.agents/skills/whole`, and point
`HOME` (plus `CLAUDE_CONFIG_DIR` or `CODEX_HOME`) at temporary folders so the user's own skills and config don't load.
Useful flags: `claude -p --output-format stream-json`, and `codex exec --json --skip-git-repo-check
--ignore-user-config -C <dir> -m <model>` (no `--ephemeral`, so the rollout is kept). `--ignore-user-config` skips
`config.toml` but keeps the sign-in in `CODEX_HOME`; an empty `CODEX_HOME` or `CLAUDE_CONFIG_DIR` needs an API key
instead. Never copy the user's auth files into a test home. Close stdin (`< /dev/null`), or `codex exec` waits on it.

**Codex gives the model the date, not the time.** An agent told to say "how long ago" a sample was taken invented
"8 minutes ago" for a 27-minute-old one. Ask for the time from the reply instead.
