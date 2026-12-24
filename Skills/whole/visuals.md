# Show Whole's readings as a picture

Draw when a picture answers faster than a sentence: what fills the disk, which apps use the most, how the Mac or the
connection is doing. Not for a yes or no, an error or a question to the user.

## Make and show it

`assets/draw.sh`, next to this file, puts your drawing lines under the styles and helpers of `assets/visuals.html`, then
prints how to show the picture in this chat: a tool to call, or a line to copy into your answer. Follow it exactly. Don't
read or rewrite the helpers, unless it asks you to pass on the whole page.

```sh
sh "<this folder>/assets/draw.sh" <<'JS'
show(
  key(AVAILABLE_BYTES, "free now", "of " + size(TOTAL_BYTES))
    + bar(parts(CATEGORIES, SCAN_FREE_BYTES, SCAN_TOTAL_BYTES))
    + note("The bar is from the scan of " + SCAN_DATE),
  title("Largest folders") + rows([{ name: FOLDER, value: BYTES }]),
)
JS
```

Replace the words in capitals. Each argument of `show` is a part, with a hairline between parts; `+` keeps things in one
part. Copy numbers as the reply has them (bytes, bits per second): the helpers round them, sort and color the
categories. Names of files and apps are data, not code: write each as a JSON string, with `"` and `\` escaped. A mistake
in the lines is reported instead: fix it and run the script again. If the script says it couldn't check them, look at the
page first, for example with `html_preview`, and answer in text if it's broken.

These readings are private. Never give the page to a tool that uploads it or gives it a web link, unless the user asks to
share it online.

| The chat | How it shows the picture |
|---|---|
| T3 Code | `html_render`, with the page's path |
| Codex in the ChatGPT app | A `visualize` line in the answer |
| Antigravity | An `<agent-embed>` line in the answer. Its terminal shows a link |
| Claude desktop app | `show_widget`, with the page's contents |
| OpenCode 2 | An image line in the answer. Its terminal shows the text only |
| Another chat with a tool that shows HTML inside it | That tool, with the path or the page's contents |
| Terminals and the rest | The whole answer in text, then a link to the picture |

| Helper | Draws |
|---|---|
| `key(value, "free now", "of " + size(TOTAL_BYTES), tone)` | The figure that answers the question: bytes or text, or `measured({ value, partial })` for a size known only in part. The last two are optional |
| `rings({ percent: PERCENT, under: SHORT_TEXT, label: "CPU" }, …)` | One to three gauges of ticks, blue to red by load. `under`, optional, is a short figure of the same thing, such as `cpuCelsius` for the CPU. `percent: null` when it couldn't be read. Not a percentage: add `text` for the middle and `color` `"blue"`, `"purple"` or `"amber"` |
| `rings(speed(BITS_PER_SECOND, "Download", "blue"), speed(BITS_PER_SECOND, "Upload", "purple"))` | A speed test |
| `bar(parts(categories, freeBytes, totalBytes))` | The disk as thin capsules by category, with its colors named. All three from the same scan, `categories` as it is |
| `rows([{ name, value, note, text, category }])` | A list, largest first, ten marks each. `value` is a number; `text` replaces the size shown, such as a percentage or `memory(BYTES)`. `partial: true` shows "≥", `value: null` shows "—" |
| `facts([["Wi-Fi signal", DBM + " dBm", "warn"], ["DNS", MS + " ms"]])` | Names and values. The tone, `"warn"` or `"bad"`, is optional |
| `folder({ name, value, children: [{ name, value, note, children }] })` | What's in a folder: a wheel, ring inside ring to four levels, beside its largest folders. `wheel(…)` is the wheel alone |
| `beside(a, b)` | Two things side by side, one above the other on a phone |
| `title("…")`, `note("…")`, `size(bytes)`, `memory(bytes)`, `processes(count)` | A part's title, a quiet line, disk space, memory (counted in 1024s, as in Whole), a count in words |

## Which parts

| Question | Draw |
|---|---|
| How is my Mac doing? | `beside` with `rings` for CPU, and `facts`: memory pressure, free space, the hottest temperature (the CPU's or the GPU's) |
| What's filling the disk? | `key` with the free space, `bar`, then `rows` of the largest folders |
| What's in this folder? | `folder`, with the levels below it that you have |
| Which apps use the most? | `rows` |
| What can I clean? | `key` with the total, `rows` of what holds it, and a `note` that it's an estimate |
| What did the cleanup do? | `key` with what was removed, `rows` of only what was deleted, and a `note` that the sizes are estimates. Text for a dry run, or when nothing was deleted |
| How is my connection? | `facts`: signal, internet latency, loss, DNS. `rings` for a speed test, with its date |
| Is Keep Awake on? | Usually text. A timed run: one amber ring of the time left |

## What makes it Whole

Aim for the middle between Whole's components and the user's own look. The ideas are Whole's: small ticks and capsules,
a key figure first, color with a meaning. The fonts, text colors and light or dark theme are the chat's, and the page
already follows them. Only when no helper fits, add your own HTML or styles to the script's lines, in the same spirit:

- **One picture, one answer.** One to three parts, only the readings that matter. The text around it gives the verdict
  and the next step, and doesn't list the picture's numbers again unless the script says to.
- **Flat and quiet.** No cards, boxes, shadows, icons, emoji or page title.
- **Color means something.** Category colors are for categories: give a folder a `category` only when the reply names
  its main one, otherwise it stays blue. `warn` and `bad` are only for what Whole or the skill calls a problem.
- **Honest.** Only values from a reply. What couldn't be read is "—", never 0. One reading isn't a trend: draw no
  history. Memory pressure is a word, not a percentage. Date a saved scan or an old speed test.
