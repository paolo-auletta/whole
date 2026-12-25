# Quick Capture geometry checks

Measured on 2026-12-09 with the production document request options: language correction, preferred English,
8-pixel minimum text height and barcode detection off. All pages are synthetic. Source HTML and the measurement
runner live in `Spikes/QuickCapture`; the supplied image is the earlier render of the original source. Exact OCR
boxes and expected heading levels are retained in `Tests/WholeKitTests/Fixtures/CaptureHeadingGeometry.json`.

## Size estimate

`H` is line-box height divided by its character-weighted body median. `A` is raw advance per character divided
by its body median, with whitespace runs collapsed. Both alone depend on the letters: Installation has narrow
letters and no descender, while Comparison has wider letters and a descender. The two h2 headings therefore
cannot reliably share a level from either raw signal alone.

`G` first divides each line's observed advance per character by the advance per character of the same text in a
fixed 16-point Helvetica reference. That removes much of the glyph-composition difference without identifying
the source font. It is then divided by its character-weighted body median. `S = H^0.1 × G^0.9` combines the signals.
Body medians include list/table paragraphs but count repeated title lines once. Structural regions exclude
list items and cells from heading candidates, including cells outside Vision's overall table outline.

The gap after a bullet makes a short item look a fifth wider than its letters. Items under 30 characters are left out
of the medians when the page has a longer line.

An inferred heading must be at most two lines and 120 characters, with G ≥ 1.18 and S ≥ 1.16. Over 40 characters it
needs G ≥ 1.20, and one or two characters also need H ≥ 1. The converter ranks up to three levels after recovering
tables (§ Heading levels), so narrow cells such as README's Tool and No do not shift the heading levels. A lone heading candidate marks a
section boundary during recovery; a heading with height evidence also rejects a multi-cell grid. Narrow README
labels such as Tool and No lack that height evidence and remain eligible cells.

Installation measures H = 0.991 in original and 0.998 in Georgia. Body lines on the same pages can reach H = 1.130
and 1.107. Vision's glyph boxes follow the visible ascenders and descenders, so proportional headings have no
minimum H.

### Heading levels

Headings are usually bold, and bold widens an `l` more than an `m`. Against regular Helvetica, `Install` came out 18%
larger than `Features` at the same size. Headings are compared with each other by the width of the ink of the same text
in a bold sans-serif and a bold serif, averaged. Ink rather than advance, because kana have wide side bearings.

Over 51 groups of headings of one level, sizes then differ by at most 1.09 (1.18 before), leaving out four pages
with several columns. Sizes of neighboring levels differ by at least 1.11 (1.07 before). A new level starts at a gap of 1.10 between
consecutive sizes. Two real sizes closer than that become one level: a 24-pixel title over 20-pixel sections can.

A line the size of the page's smallest heading, within the same 1.10, is a heading from G ≥ 1.11.

### Command lines and proportional headings

Heading candidates are excluded if their first letter is lowercase ASCII or they contain shell syntax:
an assignment, flag, filesystem path, dollar sign, pipe or redirect. The earlier height test let command lines
through at other viewport sizes. The wide command render exercises `npm install whole` and the assignment
render exercises `PATH=/tmp/bin make test`. Quick Start and Data Sources still pass the proportional G and S
thresholds. Their measured ratios were G = 1.406, S = 1.371 and G = 1.348, S = 1.295 respectively.

## Reproduction

```sh
mkdir -p .build
xcrun swiftc -parse-as-library -O Spikes/QuickCapture/measure.swift -o .build/measure-capture
.build/measure-capture Spikes/QuickCapture .build/capture-geometry
```

This renders the HTML sources with WebKit and records every paragraph line's text, normalized box and reference
advance. It needs no screen capture permission. Unit tests replay recorded Vision boxes, lists and tables from the
review pages in `Fixtures/CaptureCouncil`. The supplied, original and Georgia captures each emit one table.
Vision returns no table for the README page. The aligned-grid fallback reconstructs its four rows and three columns in Tool, Price and Open
source order. Individual cell regions prevent duplicate paragraphs when a cell extends beyond the table outline.

## XY-cut reading order and tables without a grid

Table recovery first uses the reading-order page-column partition, then groups blocks within each column into visual rows whose vertical overlap is at least half the shorter box
height, the same threshold as `CapturedText.sameLineOverlap`. Recovered tables become single solid boxes before
reading order is determined, just like Vision's explicit tables. No internal cell gutter can split a table into
page columns.

Reading order uses recursive XY-cut. One gutter test runs over all blocks, including single-line paragraphs.
A candidate must leave an uncrossed vertical band, with content stacks on both sides sharing at least 65% of
the shorter side's height. Each side needs at least three observed text lines; two rows of labels alone do not
establish page columns. At least half the shorter side's blocks and half its occupied vertical extent must have
content opposite them. Half a normal line of dilation accommodates glyph boxes that miss a nearby baseline.
Alternating chat bubbles do not supply that coverage. Full-width titles and footers stay outside the columns.
Aligned cell grids are reserved during this test, so their internal gutters remain available for table recovery.

The following comparison records the earlier round-three experiment, before the general gutter rule replaced
its wrapped-anchor and native-order tie-breaker paths. The current rule preserves all ten outputs.

The comparison used a single frozen set of Vision line and paragraph observations per page. The native-only
experiment kept paragraph order, moved the separately reported title to its page position, and inserted lists
and tables before the first lower paragraph in their column, or after the last in that column. The third
run kept ordinary XY cuts and used the native overlap tie-breaker for otherwise ambiguous gutters.

| Page | Previous XY-cut | Vision order with geometric insertion | XY-cut with Vision tie-breaker |
|---|---|---|---|
| Two-column | Pass | Pass | Pass |
| Aligned columns | Pass | Interleaves columns | Pass |
| Short columns | Pass | Interleaves columns | Pass |
| Six-message chat | Pass | Groups messages by side | Pass |
| Newsletter, tight spacing | Pass | Pass | Pass |
| Newsletter, wide spacing | Interleaves columns | Interleaves columns | Pass |
| Article with narrow sidebar | Interleaves sidebar | Pass | Pass |
| Original | Pass | Pass | Pass |
| Georgia | Pass | Pass | Pass |
| README | Pass | Pass | Pass |

The current gutter rule reads the wide newsletter's library section before the bus section, then reads the
orientation article before its sidebar. The split sidebar observations now form one sentence:
“Registration opens at nine on Monday morning.”

Table recovery scans regions outside Vision tables for consecutive rows with aligned cells. Two-column grids
need at least three rows, and larger grids need at least two. At least two rows need multiple single-line cells
to establish the column anchors. The converter uses median left, center and right positions to support centered
headers and right-aligned values. It fills one missing cell only when exactly one column placement fits. Once
the grid is established, wrapped paragraphs of up to six recognized lines can occupy a cell in one column.
Wrapped prose in multiple columns rejects the grid. Fully empty trailing Vision rows are dropped. A majority of
sentence endings in a column rejects the grid unless another column consistently contains short labels.
A single toolbar row and two rows of two labels stay prose. Three clearly aligned settings key/value rows can
become a table with the first row as the header.

### Cells

Vision can join neighboring cells into one line, leave a lone digit out, or misread it. Three steps follow recognition,
all from geometry:

- `CaptureColumns` splits joined lines. Vision often spreads a joined line's words evenly, which hides the gap, but the
  line's two ends are right. Letter widths measured in from both ends leave the gap in the middle. Inside a table the cut
  has to land where the next columns start and fill cells that were empty. Word positions count on their own when they
  match two or more columns, or one whose other cells hold the same kind of number. Without a table, three rows in a run
  have to agree on where the second cell starts, or end in numbers along one right edge.
- `CaptureCellRepair` reads again the cells that show ink but have no text, or that mix digits with accented letters
  (`1:32:0ąśł`). It lays them out between two copies of a word from the same table and reads them all in one more
  request. A reading counts only when both copies come back alike. A table with nothing missing costs no request.
- A cell holding only `O`, `l`, `З` and the like, after any currency, is a number when half of its column is.

A bold header row looks up to 1.35 times its cells' size and is still part of the table, as long as no later row has a
heading.

### Lists

`CaptureMarker` is the one definition of a bullet or number. Chinese and Japanese write no space after it, and Vision
can miss Korean's. Vision makes a list only of several items and can leave one out: a bullet alone is a list, and a
missed item joins the list right above or below it at the same indent. `I.` right above `2.` is `1.`, which Gill Sans
draws alike.

### Structure measured

On 2026-12-25, over drawn pages with known headings, lists and tables. "Unseen" pages use fonts, sizes, colors and texts
that hadn't guided any change when they were first read; the numbers are from that first reading, by the app before
this work and after it.

| Found correctly | Unseen, before | Unseen, after | All pages drawn for this, after |
|---|---|---|---|
| Heading and level | 95% | 97% | 98% |
| List item, kind and depth | 88% | 92% | 97% |
| Table row, every cell | 77% | 92% | 98% |

The repository's own pages in `Spikes/QuickCapture` read as before, apart from one recovered digit and one sidebar title
that became a heading.

Known limits: an item Vision doesn't read at all leaves its children one level too high; a quote right after a list, with
no bar to see, reads as part of its last item; a single wrong letter in an item isn't corrected.

## Monospaced text

Code, commands and terminal output are found by geometry alone (`CaptureCode`), with no keywords, so any programming
or human language works. In a monospaced font a line's width follows how many characters it has; in any other font it
follows which characters they are. A block needs at least three lines of eight or more columns whose median deviation
from one width per character stays under 2% and is less than half their deviation from one width per letter shape,
70% of word gaps near one column, and four fifths of the lines starting on the same grid. Shorter and misread lines
join when they sit on that grid. The finished block is checked again: over all its lines the even widths must still
fit 1.5 times better, with at least one space for every two lines. Without the second check a narrow column of system
font and a five-item sidebar passed by chance.

A block copies as it's laid out, with its indentation, inner spacing and blank rows, and Markdown fences it. Lines without word positions (fixtures from before this check) are never code
and follow the wrap rules below.

The grid also settles what the recognizer gets wrong: spaces it adds around punctuation, `''` in one column (`"`),
and a closing `"` read as `'` when nothing else closes the string.

### The font doesn't make it code

Many people write notes in a monospaced font, and the first version fenced their paragraphs and lists. So
`CaptureCodeSections` splits a block where a row is more than 1.25 rows down and judges each section by what it says:

- **Code:** a third of its rows have code's layout (`{`, `;`, a prompt, a comment, columns lined up with spaces) or
  its symbols (`=`, `()`, `::`, `key: value` in lowercase, two fifths of the row in words no sentence has). In a
  paragraph that wraps, only the layout counts, so it can mention `load()`.
- **Prose:** its rows wrap, it's a list, or it's one whole sentence of six words or more with no prompt in the block.
- **Neither** (a commit message, `import Foundation`): code when it's a whole number of rows from code. In a page that
  has prose, a sentence isn't.

A paragraph indented under code with more code after it is a docstring and stays. With no symbols at all (`git fetch
origin`), rows are code when the text around them is in another font, or when all start lowercase and none ends a
sentence. Rows that say much the same (a log) fit any font's widths, so two thirds of them need symbols instead.
None of it uses words of a language.

Measured on 17 pages in six looks (Menlo, SF Mono, Courier New and PT Mono for the whole page, and system or Georgia
text with Menlo code): 54 of 60 code blocks fenced and no prose. On the four looks and 16 pages first read, the
version before got 26 of 40 and fenced 11 stretches of prose. What's left is Vision's reading: a log it takes for a
table, small rows it misreads. Numbers spaced out in columns inside code can still come apart.

### Inline code

Vision often reads inline code as its own piece, in a lower box, and a sentence came out as three paragraphs. Pieces
at most 2.5 characters apart on one row are the same line up to a height ratio of 1.7, instead of 1.3, and a bullet
read on its own joins the code its item starts with.

### Rows Vision leaves out

Vision skips a brace alone on its row and sometimes a whole line. The grid shows both: ink where a row should be with
no text, or a line whose characters miss its width by about a column (0.95). `CaptureCodeRepair` lays those rows out
in one image, the short ones beside a word of the same block, and reads them in one more request, twice at most. A
reading counts only when that word comes back unchanged and the characters fill their ink, so nothing is guessed. A
block read whole costs no extra request.

## Languages

Recognition uses the languages set on the Mac. Everything after it goes by where lines end, never by the reader's
language:

- Chinese and Japanese wrap after any character and join without a space.
- Scripts without capitals (Korean, Arabic, Hebrew, Hindi, Thai) are prose. Only a small Latin letter can start a
  command.
- A selection starting mid-sentence reflows when three or more lines of several words, free of shell syntax, run to
  one edge. `proseWords` is English and only adds evidence for shorter runs.
- Vision can report every wrapped line as its own paragraph. They merge when the first reaches its column's edge.
  Before a capital or a digit they must also be as close as the paragraph's own lines (1.12 times its pitch, or 1.4
  line heights for a line alone), and a lone finished sentence never merges.
- A tilted line has a taller box, so text is the same size when its letters are as wide (5%).

A selection that reads as empty, or with a confidence below 0.3 in every line, is tried once more with a 60-pixel
margin and language detection. Pages in Chinese, Japanese or Korean read as empty or as a few wrong characters (at most
0.23) on an English-only Mac, and so did some single lines cropped close to their letters. A doubtful reading is replaced
only when the new one is mostly in a script without capitals, so a code or a path on its own, which can also stay below
0.3, keeps its first reading. Detection stays off otherwise, because it invents other scripts from letters cut by the
selection's edge.

### Measured

On 2026-12-25, over 122 drawn pages with known text (code, prose, tables, interface text, ten languages, short
snippets, light and dark), on the document path:

| Pages | Characters wrong, before → after | Lines or paragraphs exact |
|---|---|---|
| Code | 5.41% → 1.24% | 134 → 173 of 205 |
| Prose, English and Italian | 4.14% → 0.02% | 24 → 25 of 27 |
| Ten languages, Mac set to each | 4.42% → 0.19% | 17 → 30 of 32 |
| The same pages, English-only Mac | 17.88% → 0.29% | 14 → 27 of 32 |
| Short code snippets | 4.15% → 2.24% | 54 → 57 of 72 |

In code, 124 of 146 indented lines keep their exact indentation; none did before. These pages also guided the
work, so expect a little less elsewhere.

## Text and clipboard

Document OCR and fallback OCR share one wrap-evidence rule (`CaptureWrapMeasure.rightEdge(_:)`). A longest line
alone is not evidence that the next line wraps. Command invocations (shell prompts, flags/paths/assignments at
line start, pipes/redirects, repeated command prefixes, or short lowercase commands) keep their breaks. Non-command
runs need sentence prose evidence or at least three multi-word lines clustering within four glyph advances of one
edge. A next word joins only when it would not fit in the remaining space. This replaces the 85% shortcut.

Complete-sentence capitalized prose uses its own paragraph measure even when it mentions flags or paths such as
`--verbose` or `node_modules/.bin`. Lowercase-led runs without shell-command prefixes or repeated command tokens
require prose-length leading lines (at least five words or internal prose punctuation) plus a measured wrap before
reflowing. Four glyph advances of uncertainty accommodate ragged prose ends. This preserves earlier two-line
article paragraphs while command snippets keep their line boundaries in both OCR paths. The same font-aware
word-width estimate serves both OCR paths.

The converter keeps Vision's paragraph transcript when all its lines wrap, joining any remaining transcript
newlines with the same hyphen-preserving rule. A transcript separator cannot override a measured soft wrap:
the left docs navigation page's permissions sentence reaches about 98% of its column measure and stays joined.
A geometrically detected hard break rebuilds the paragraph
from its lines. ASCII hyphens stay, and explicit soft hyphens are removed when joining wraps. Title overlaps
are matched by line. When the remaining paragraph lines share the title line's size within the 1.12 level
tolerance, the whole paragraph is the heading. The assembled heading passes the lowercase/command exclusion. List marker validation uses the first covered line, and the item is checked against its
transcript or the text from all covered lines. Tight OCR splits can join within an item. Separate passages such
as checklist commands and explanations keep their paragraph breaks. Filtered lists use the bounds of their
surviving items. Numbered candidates are grouped by column and indentation before sequence validation. Consecutive parents
attach indented children only inside their run's horizontal region, so numbered substeps remain nested and the
install sidebar keeps its own list. Item text is reflowed from covered lines grouped by Vision paragraph, using
the item's lines as context; a joined item transcript cannot join two commands.

Headings, lists and tables offer Copy as Markdown, including when a list already looks identical in plain
text. Markdown mode also supplies UTF-8 HTML. Paragraph-only captures copy as text.

## Round-five checks

The new frozen inputs cover a newsletter with Library/Bus sections, a left docs rail, nested numbered steps,
a wrapped title, Redis commands at 0/8/16/24 px padding, a wide docs navigation rail, a right-hand table of
contents and commands inside numbered installation steps. Opus's three pages render at 1100 × 900; Sol's pages
render at 900 × 825. The wrapped title is checked at 285 px (four OCR lines) and 465 px (two OCR lines).
The paragraph's line sizes share the 1.12 level tolerance, so both widths emit one complete heading.
Original, Georgia and README retain their earlier 760 px viewport and output bytes in text, Markdown and HTML.
Within a candidate grid, Georgia's Tool glyph box reaches about 1.22 times the cell-height median, so height
above 1.3 times that median is required to treat an apparent heading as a grid boundary. The page partition
already excludes heading/prose newsletter columns before this check.

Only the article-sidebar expected output changes: “Registration opens at nine on Monday morning.” is one
paragraph. A wrapped prose observation can join the next same-column observation within one glyph of its left
edge and one of its own line pitches vertically, when its last line has no sentence-final punctuation and the
continuation starts lowercase or looks wrapped. Matching glyph-height evidence prevents a heading/body join. Advance width alone is unsuitable here because
justification can stretch the spaces between words. Short
single-line labels retain their boundaries.

`CaptureThresholds` names the geometry thresholds above, with measurement-section references on every constant.
The shared warmup owner expires after 60 seconds; late completion cannot release its successor's ownership.
The ordinary recognition deadline remains two seconds. Tests inject a clock and the same OCR-piece transform
used by production fallback (`CapturedText.clean`), without relying on elapsed wall time.

## Round-six checks

Sixteen supplied Chromium renders are frozen as `r6-*.input.json` and matching Markdown. Their HTML sources
are in `Spikes/QuickCapture`. They cover short commands, shell continuations, standalone terminal output,
compact left and right rails, a short newsletter, numbered steps with commands or explanations before nested
steps, ordinary and wrapped option tables, justified fragments, explicit and soft hyphens, and ordered markers.
Fresh Vision observations came from the supplied PNGs at 1800 × 1200. Earlier fixtures, including original,
Georgia and README, retain their text, Markdown and HTML bytes.

Ownership of an indented list block continues until the next peer step, section heading or outdented block.
Explanations, commands and nested lists use the same ownership region and retain their vertical order in text,
Markdown and HTML. The former parent-to-child gap cap is gone; an explanation no longer ejects later substeps.
The heading size baseline includes all source text, including text moved into a list item's continuation.

Vision tables are validated before their regions remove paragraph text. An empty header or mostly single-cell
rows rejects the table proposal and retains the source text. Adjacent single-cell rows can continue a wrapped
cell when their combined text span contains a neighboring label's line box; the closest line gap chooses the
row. The wrapped options fixture becomes four rows, without the artificial blank-key row. Vision recognizes
its final flag as `mode`, and the converter preserves that OCR text.

Within each resolved column, observations overlapping by at least half the shorter height merge into one line,
ordered by x, before vertical paragraph assembly. Known lists, accepted tables and candidate grids reserve
their cells. This joins the separately reported “before” fragment to “environment” without joining table cells.

## Round-seven checks

Nine fresh WebKit renders (`820 × 440` viewport, `1640 px` snapshot width; HTML sources in `Spikes/QuickCapture`)
through the production Vision adapter are frozen in `Fixtures/CaptureCouncil` (`two-prose-columns-banner`,
`two-column-excerpt`, `git-commands`, `toc-wrapped-link`, `sparse-deployment-table`, `server-logs`,
`grouped-header-table`, `list-with-table`, `bullet-with-substeps`), plus updated expectations for
`r6-continuations`.

- **Column evidence from wrapped paragraphs:** `CaptureReadingOrder.columns` counts lines inside wrapped
  observations without requiring two observations per side (each side still requires at least three stacked lines,
  or two lines beside at least five across a 1.5-line gap). `CaptureParagraphAssembly` requires positive same-line
  evidence before merging fragments across paragraphs.
- **Shell commands and continuations:** `CaptureWrapMeasure` requires non-command multi-word lines before using
  three equal widths as a wrap edge, and `CapturedText.looksWrapped` never joins across a trailing `\`.
  `CaptureReconciliation` merges backslash-continued Vision paragraphs without adding them to `joinedLineBreaks`,
  and drops false Vision `isTitle` duplicates that do not meet heading criteria.
- **Independent paragraph-merge evidence:** `mergingParagraphs` requires inter-paragraph pitch within 1.25×
  the paragraph's internal pitch (`toc-wrapped-link` measures ~1.32× vs 1.04–1.15× on split prose), lowercase
  continuation, and sentence or hyphen evidence so compact TOC links stay separate.
- **Table cell placement and sparse rows:** `CaptureTables` establishes column X-spans from populated rows'
  single-column line boxes, re-anchors misplaced spanning cells (`Storage` over `Disk`), promotes interior
  aligned spanning rows, splits the table around any rejected row so released text is never suppressed, checks
  horizontal alignment before joining wrapped donor rows, and preserves sparse rows once at least two populated
  rows establish the grid.
- **Bullet parents and list-owned tables:** `CaptureListOwnership` applies the same indentation and peer-boundary
  ownership rule to validated bullet parents and positioned tables.

## Round-eight checks

Ten fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`)
through the production Vision adapter are frozen in `Fixtures/CaptureCouncil` (`middle-spanning-log`,
`sparse-table-right-aligned`, `two-column-compact-sidebar`, `three-lines-separate-inset-command`,
`commands-final-dot`, `paragraph-wrapped-leading-lowercase`, `toc-link-gap-2`, `toc-link-gap-4`,
`tail-table-belongs-to-step`, `nested-lists-with-continuations`).

- **Interior spanning and rejected table rows:** `CaptureTables.repaired` promotes single-cell interior spanning
  rows aligned with their first overlapped column (`middle-spanning-log`, `sparse-table-right-aligned`), splits
  tables into contiguous segments around any rejected row, and `CaptureDocument` uses kept cell boxes for
  deduplication whenever present so released rows never disappear.
- **Compact sidebars and fragment merging:** `CaptureParagraphAssembly` merges fragments from different paragraphs
  only when one lies inside the other paragraph's horizontal span or their horizontal gap is within 1.5 line
  heights without entering a separate left-aligned vertical stack. `CaptureReadingOrder.columns` requires
  crossing banners to span both columns, preventing sub-pixel x-jitter from promoting a sidebar heading above
  the main column (`toc-link-gap-2`, `toc-link-gap-4`), and splits a two-line sidebar beside a five-plus-line
  article across a wide gap (`two-column-compact-sidebar`).
- **Command runs vs lowercase prose:** `CaptureWrapMeasure` no longer borrows an external sentence edge to join
  command runs (`three-lines-separate-inset-command`) and requires explicit prose-wrap length for lowercase-first
  runs without shell syntax (`commands-final-dot` stays separate while `paragraph-wrapped-leading-lowercase`
  reflows cleanly in both OCR paths).
- **Compact TOC links:** `mergingParagraphs` requires lowercase continuation plus sentence or hyphen evidence,
  preserving `Test connection` and `configure profile` in `toc-link-gap-2` and `toc-link-gap-4`.
- **Native list items overlapping tables:** `CaptureReconciliation` excludes accepted table-cell lines before
  rebuilding native list items and shrinks overlapping item boxes, while `CaptureListOwnership` matches native
  items by their validated lead line so tables under a final step never duplicate the step or table headers
  (`tail-table-belongs-to-step`).

## Round-nine checks

Six fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift` alongside the 19 round-7/round-8 pages) through the production Vision adapter
are frozen in `Fixtures/CaptureCouncil` (`docker-npm`, `identifier-prose`, `steps-table-inner`,
`repeated-section-header`, `lists-sidebar`, `toc-node`).

- **Repeated commands vs prose mentioning flags/paths:** `CaptureWrapMeasure` keeps adjacent lines with repeated
  command prefixes separate (`docker-npm`) while allowing capitalized sentences mentioning `--verbose` and
  lowercase-led prose sentences mentioning `node_modules/.bin` (`identifier-prose`) to reflow in both OCR paths.
  The unused `context` parameter on `CaptureWrapMeasure.rightEdge(_:)` is removed.
- **Lists inside accepted table cells:** `CaptureReconciliation` suppresses native list items whose box (or lead
  line when no non-table lines remain) is covered by an accepted table cell (`steps-table-inner`), while keeping
  partial-overlap trimming for steps that own a following table (`tail-table-belongs-to-step`).
- **Spanning cells over distinct columns and centered section headers:** `CaptureTables` splits proposed spanning
  cells whose same-baseline line observations map unambiguously to distinct columns (`Hostname`, `localhost`,
  `Server address`) and promotes centered interior single-cell spanning rows inside `table.box`
  (`repeated-section-header`).
- **List line counts in column reading order:** `CaptureDocument` passes observed line counts for positioned lists
  and tables to `CaptureReadingOrder` so multi-item lists beside a sidebar establish their column (`lists-sidebar`).
- **Identifier dots in compact TOCs and overlapping fragment dedupe:** `CaptureReconciliation.mergingParagraphs`
  ignores dots inside identifiers like `Node.js` and requires a measured wrap at the boundary (`toc-node`);
  `CaptureParagraphAssembly` drops covered duplicate fragments whose words are already reproduced by a fuller
  overlapping observation (`rejectedInteriorTableRowNeverDisappearsAndSplitsTableSegments`).

## Round-ten checks

Five fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`mixed-install-commands`, `punctuated-repeated-commands`, `list-side-table`,
`wrapped-inline-path-and-comparison`, `centered-table-section-heading`).

- **Per-boundary command detection vs wrapped inline paths and comparisons:** `CaptureWrapMeasure` checks each
  boundary and line for command starts, inline CLI flags (`-m`, `--branch`, `--json`), repeated command prefixes
  (even when echoed text ends with `.`), and shell pipes/redirections while excluding numeric comparisons like
  `< 100`. Mixed install snippets (`brew install` / `corepack enable` / `python -m pip install`, `git clone` /
  `cd service`) stay separate in both OCR paths (`mixed-install-commands`, `punctuated-repeated-commands`), while
  measured prose continuations reflow across wrapped paths like `/etc/whole/settings.yaml`, flags like
  `--verbose`, and numeric comparisons (`wrapped-inline-path-and-comparison`). The unused `context` parameter is
  removed from `CapturedText.reflow`.
- **Sidebar tables beside numbered steps:** `CaptureListOwnership` excludes table-covered cell paragraphs from
  gutter resolution, gives accepted tables their observed row count, and requires an owned table to share its
  parent step's resolved column region (`list-side-table`).
- **Centered interior spanning headings:** `CaptureTables` preserves Vision's full-width column span for an
  isolated centered interior spanning cell instead of shifting it to an inner column
  (`centered-table-section-heading`).

## Round-eleven checks

Four fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`short-list-side-table`, `right-sidebar-steps-and-table`, `version-comparisons`, `wrapped-cli-option-prefix`).

- **Horizontal alignment for list-owned tables:** `CaptureListOwnership` requires an owned table to start below
  its parent step, overlap the step's horizontal span, and stay within nested block indentation
  (`contextInsetLines`). Sidebar tables beside two-step lists stay separate even when no page gutter qualifies
  (`short-list-side-table`), while genuine indented step tables stay owned (`right-sidebar-steps-and-table`).
- **Decimal comparisons and prose UI pipes:** `CaptureWrapMeasure.hasShellOperator` requires alphabetic filename
  characters on both sides of `.` for single-angle redirections and excludes prose sentences with clause
  punctuation from pipe detection, so `< 4.2`, `> 1.5 GB`, `< 3.8`, and `Development | Production,` reflow cleanly
  in both OCR paths (`version-comparisons`).
- **Wrapped CLI option prefixes:** `CapturedText.joiningLines` and `CaptureWrapMeasure` join standalone `--`
  (or `-` before `-name`) option prefixes directly to their wrapped option token without inserting a space,
  preserving `--cache-dir=/tmp/build-cache` in fallback OCR while keeping spaced prose dashes intact
  (`wrapped-cli-option-prefix`).

## Round-twelve checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`nested-wide-indent-table`, `quoted-shell-pipelines`, `wrapped-prose-dashes`).

- **Wide-indented nested tables inside a resolved column:** `CaptureListOwnership` uses the resolved column
  membership when a page gutter exists (requiring only horizontal overlap with the list's span when no gutter
  resolved), keeping widely indented tables owned by their parent step (`nested-wide-indent-table`) while still
  excluding sidebar tables beside short two-step lists (`short-list-side-table`).
- **Quoted arguments in shell pipelines:** `CaptureWrapMeasure` strips single- and double-quoted segments before
  scoring prose words for pipe and command detection, keeping `grep 'the server is ready' ... | tee ...` and
  `echo 'the server is offline' | tee ...` on separate lines in both OCR paths (`quoted-shell-pipelines`).
- **Wrapped prose double-dashes vs CLI options:** `CapturedText.joinsOptionPrefix` requires positive option syntax
  (`=`, `-`, `_`, or a following `flag`/`option` noun) before joining a word after `--`, and `CapturedText.reflow`
  uses the joined line result rather than Vision's glued transcript across spaced `--` prose breaks so both OCR
  paths preserve `-- check`, `-- restart`, `-- verify`, and `-- send` (`wrapped-prose-dashes`).

## Round-thirteen checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`wrapped-bare-cli-options`, `wrapped-prose-compound-dashes`, `wrapped-prose-ui-pipe`).

- **Surrounding option context for wrapped `--`:** `CapturedText.joinsOptionPrefix` checks for option-value syntax
  (`=`, `_`), an option-introducing word before `--` (`with --`, `set --`, `pass --`, etc.), command context, or a
  following `flag`/`option` noun rather than treating any hyphenated word after `--` as a flag. Both OCR paths now
  keep `--dryrun`, `--verbose`, `--force`, and `--output` intact (`wrapped-bare-cli-options`) while keeping
  compound prose dashes like `safe -- double-check` and `workstation -- re-enable` spaced
  (`wrapped-prose-compound-dashes`).
- **Mid-paragraph UI pipes in wrapped prose:** `CaptureWrapMeasure.hasShellOperator` preserves quote stripping and
  requires a non-prose line with a command-like pipe target (`|` followed by a lowercase command/path token), so
  wrapped continuation lines containing `English | Italian` or `Development | Production` reflow cleanly in both
  OCR paths (`wrapped-prose-ui-pipe`).

## Round-fourteen checks

Two fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`wrapped-infinitive-dashes-and-pipes`, `wrapped-common-cli-flags`).

- **Infinitive prose dashes vs common `--all`/`--from` flags:** `CapturedText.joinsOptionPrefix` distinguishes
  strong option introducers (`with --`, `option --`, `flag --`, etc., which allow common-word flags like `--all`
  and `--from`) from infinitive prose clauses (`ready to run -- verify`, `ready to use -- double-check`,
  `safe to disable -- restart`), keeping both sides accurate in Document and Fallback OCR
  (`wrapped-infinitive-dashes-and-pipes`, `wrapped-common-cli-flags`).
- **Lowercase UI pipes inside open prose sentences:** `CaptureWrapMeasure` separates unambiguous shell
  redirections from bare pipes (`|`), so an open prose sentence continues across a measured wrap containing
  `dev | staging | prod` or `light | dark | automatic` while standalone shell pipelines stay on separate lines
  (`wrapped-infinitive-dashes-and-pipes`).

## Round-fifteen checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`wrapped-imperative-pass-flag`, `prose-above-pipeline`, `opening-line-ui-pipe`), and
`wrapped-infinitive-dashes-and-pipes` is trimmed to six paragraphs so `json | csv | tsv` fits unclipped within the
600 pt viewport.

- **Imperative `pass --all` before common-word filtering:** `CapturedText.joinsOptionPrefix` evaluates
  non-infinitive imperative option introducers (`pass --`, `set --`, etc.) before rejecting common English words
  like `all`, fixing `pass --all` while keeping infinitive prose dashes (`ready to run -- verify`,
  `ready to use -- double-check`, `safe to disable -- restart`) spaced (`wrapped-imperative-pass-flag`).
- **UI choice pipes vs standalone shell pipelines:** `CaptureWrapMeasure.hasShellPipe` excludes plain UI choice
  lists (`light | dark | automatic`, `dev | staging | prod`, `json | csv | tsv`) directly and keeps
  `hasShellOperator` active in `allowsJoin`, so `Select light | dark | automatic` on an opening line reflows in
  both OCR paths (`opening-line-ui-pipe`) while `cat app.log | grep failed` below an unpunctuated prompt stays on
  its own line (`prose-above-pipeline`).

## Round-sixteen checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`wrapped-ui-pair-pipes`, `multi-stage-pipelines`, `predicate-set-dashes`), and
`wrapped-infinitive-dashes-and-pipes` drops its monospace `<code>` wrapper around `--all` so Vision reads
`--all` instead of `--a11`.

- **Whole-paragraph pipe classification (`CaptureWrapMeasure.hasShellPipe(at:in:)`):** Rather than guessing from
  a single line's segment count, plain-word pipes (`|`) use surrounding paragraph context — sentence-ending
  punctuation, lowercase sentence continuations (`your copy.`, `relaunching the app.`), or a mid-phrase preceding
  line — to distinguish inline UI alternatives (`json | csv`, `light | dark`, `json | csv | tsv`) from standalone
  multi-stage shell pipelines (`cat events | sort | uniq`, `printf hello | sort | uniq`, `who | sort | uniq`).
  When Vision drops `|` glyphs from a monospace `<pre>` pipeline (`cat events sort uniq`), a typographic advance
  shift (`CaptureTypography.advance(of:)`) combined with zero prose words and no continuation still keeps the
  command separate from adjacent prose (`wrapped-ui-pair-pipes`, `multi-stage-pipelines`).
- **Clause-initial imperative option introducers (`CapturedText.joinsOptionPrefix`):** Imperative CLI verbs
  (`pass`, `set`, `use`, etc.) join a wrapped `--` onto a common-word flag (`--all`, `--from`) only when
  clause-initial (line start, after `, ; : .`, or after `please`/`then`), and never join non-flag clause starters
  (`then`, `the`, `you`, etc.). Predicate and coordinated past-participle prose dashes (`ready for use -- all`,
  `already set -- all`, `already set -- then`, `as set -- all`, `configured and set -- all`) keep their spaces
  (`predicate-set-dashes`).

## Round-seventeen checks

Two fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`pipeline-lowercase-followup`, `wrapped-coordinated-pass-flag`).

- **Geometric wrap proof and monospace shift for shell pipes (`CaptureWrapMeasure.hasShellPipe(at:in:)`):**
  `hasLowercaseSentenceContinuation(after:in:)` requires `CapturedText.looksWrapped` at the pipe line's
  boundary before treating a lowercase follow-up (`then check your results.`) as evidence of a wrapped prose
  sentence, and `hasShellPipe` checks shell-only markers (quoted arguments, prompts, redirects, inline flags such
  as `-w`, and monospace `<pre>` advance shifts) before prose-word counts. Short or monospace pipelines like
  `who | sort`, `cat events | sort | uniq`, `printf hello | sort | uniq`, and `echo this is a test | wc -w` stay
  separate from both preceding prompts and lowercase follow-ups in both OCR paths (`pipeline-lowercase-followup`).
- **Coordinated imperative CLI flags (`CapturedText.joinsOptionPrefix`):** Non-past-participle imperative verbs
  coordinated with `and`/`or` (`Open the menu and pass --all`, `Back up your changes and pass --from`) join common
  CLI flags when the clause is not declarative and the flag is followed by a flag continuation rather than a prose
  clause (`The tests run and pass -- all you need`), while coordinated past-participle `set`
  (`Everything is configured and set -- all you need` in `predicate-set-dashes`) stays spaced
  (`wrapped-coordinated-pass-flag`).

## Round-eighteen checks

Two fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`declarative-coordinated-dashes`, `quoted-ui-pipe-prose`).

- **Declarative clauses and flag continuations (`CapturedText.joinsOptionPrefix`):** Coordinated imperative
  joining (`and`/`or` before `pass`, `use`, etc.) rejects clauses opening with a declarative subject (`The tests
  run and pass -- all remaining checks`, `The tests run and pass -- from here`) and requires a CLI flag
  continuation (`to`, `before`, `when`, punctuation, etc.) after common-word options (`Review the rules and use --
  all of your permissions` stays spaced while `Open the menu and pass --all before` and `Back up your changes and
  pass --from to` join) (`declarative-coordinated-dashes`).
- **Quoted UI choices vs quoted shell pipelines (`CaptureWrapMeasure.hasShellPipe(at:in:)`):** Quoted tokens are
  checked after prose-word/clause context, so `To export a report, select "compact" | detailed` reflows in both
  OCR paths while quoted shell pipelines (`printf "%s\n" 'this is a line' | sort`, and `grep 'the server is ready'
  app.log | tee ready.log` in `quoted-shell-pipelines`) and monospace `<pre>` commands (`echo this is a test | wc`,
  even when OCR drops `|`) stay separate (`quoted-ui-pipe-prose`).

## Round-nineteen checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`wrapped-flag-values`, `serial-comma-prose-dashes`, `quoted-pipelines-and-choices`).

- **Flag values, serial-comma subjects, and prose-object clauses (`CapturedText.joinsOptionPrefix`):** Value-taking
  flags like `--from main`, `--from HEAD`, and `--from v2.4.0` recognize a single flag value followed by a
  continuation token or structured identifier (`wrapped-flag-values`). Declarative detection checks both the
  sentence start and the current non-serial clause start (`The tests run, validate, and pass -- all before`), and
  coordinated imperatives reject prose direct-object followers (`Tests run and pass -- check the logs`)
  (`serial-comma-prose-dashes`).
- **Path-after-pipe, hard-break lowercase pipelines, and short quoted UI choices
  (`CaptureWrapMeasure.hasShellPipe(at:in:)`):** Paths/filenames after `|` (`| tee report.txt`) and unpunctuated
  lowercase pipe lines with a geometric hard break (`echo this is "a test" | wc` in proportional font) stay
  separate, while wrapped quoted UI choices (`Choose "compact" | detailed`, `Select "light" | dark mode`) reflow
  via `hasLowercaseSentenceContinuation` before the fallback quote check (`quoted-pipelines-and-choices`).

## Round-twenty checks

Three fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`declarative-leadin-flags`, `filename-ui-choice-pipes`, `uppercase-continuation-pipes`).

- **Separate clauses after declarative lead-ins (`CapturedText.joinsOptionPrefix`):** Serial list commas
  (`The tests run, validate, and pass`) remain inside the declarative clause while a comma starting a new clause
  (`The comparison is ready, so open the menu and pass --all` / `--from main`) resets the clause starter, and
  quoted flag values (`--from "release candidate"`) are recognized as structured values
  (`declarative-leadin-flags`).
- **Bare filename choices and uppercase prose continuations (`CaptureWrapMeasure.hasShellPipe(at:in:)`):** The
  early path-after-pipe check requires a shell target command + path/filename (`| tee report.txt`,
  `| tee "report.txt"`) or slash path (`| /usr/bin/sort`) rather than a bare filename choice (`summary |
  report.pdf`), and the early lowercase hard-break check tests actual wrap geometry (`!isWrappedToNextLine`)
  rather than requiring a lowercase next token, so wrapped prose continuing with proper nouns or acronyms
  (`GitHub Actions`, `GitLab CI`, `PDF download`) reflows in both OCR paths (`filename-ui-choice-pipes`,
  `uppercase-continuation-pipes`).

## Deterministic wrap and delimiter contract

Like ASCII hyphenation ("join wraps without guessing word spelling"), Quick Capture uses only explicit syntax,
typography, and wrap geometry rather than English grammar inference:

- **Wrapped `--` tokens (`CapturedText.joinsOptionPrefix`):** Joins without a space only on unambiguous option
  syntax (`=`, `_`, or `-` before `-name`), strong non-clause-ending option introducers (`with --`, `without --`,
  `using --`, `via --`, `option --`, `flag --`, `switch --`, `passing --`, `setting --`, etc.), command-line
  prefixes, or a following `flag`/`option` noun. General English verbs before plain words (`pass --`, `set --`,
  `use --`) stay spaced rather than attempting declarative-vs-imperative grammar parsing, avoiding prose
  corruption across parentheticals and coordinated clauses (`predicate-set-dashes`,
  `declarative-coordinated-dashes`, `serial-comma-prose-dashes`).
- **Inline UI `|` choices vs shell pipelines (`CaptureWrapMeasure.hasShellPipe(at:in:)`):** Treats an unquoted `|`
  as a shell pipeline on explicit shell signals (prompts/assignments, redirects, inline flags, monospace `<pre>`
  advance shifts, or an unquoted `|` followed by a slash path or `<cmd> <file.ext>`) and on standalone non-prose
  pipelines (`cat events | sort | uniq`, `who | sort`, `printf hello | sort | uniq`). Wrapped prose containing `|`
  (quoted labels like `"compact | see report.pdf" | detailed`, bare filename choices like `summary | report.pdf`,
  config paths like `summary | detailed in settings.json`, or uppercase continuations like `GitHub Actions` /
  `GitLab CI`) reflows in both OCR paths (`quoted-pipelines-and-choices`, `filename-ui-choice-pipes`,
  `uppercase-continuation-pipes`). Intentional non-goal: a flagless, pathless pipeline whose unquoted arguments
  contain multiple prose words and is rendered in the exact same proportional font as surrounding prose
  (`pre { font: inherit }` with `echo this is "a test" | wc`) is not distinguished by command-name dictionaries.

## Round-twenty-two through round-twenty-seven checks

Six fresh WebKit renders (`840 × 600` viewport, `1680 px` snapshot width; HTML sources in `Spikes/QuickCapture`
and registered in `measure.swift`) through the production Vision adapter are frozen in `Fixtures/CaptureCouncil`
(`proportional-shell-pipelines`, `short-filename-choices`, `multiline-markdown-delimiters`,
`quoted-flag-pipes-and-choices`, `attached-redirect-and-key-flags`, `empty-flag-and-quoted-redirect`).

- **Unified shell-line lexer (`CaptureWrapMeasure.ShellLine`):** One quote- and escape-aware tokenizer feeds every
  pipe, redirect, flag, path, and prose-word check in `CaptureWrapMeasure` (`hasShellPipe`,
  `hasLowercaseSentenceContinuation`, `isStandaloneCommand`, `allowsJoin`, `isProse`, `isRepeatedCommandBoundary`).
  Unquoted POSIX redirection operators (`>>`, `<<`, `2>`, `2>&1`, `>`, `<`) tokenize independently from attached
  quotes (`>>"report.txt"`, `>"report"`), `2>` ignores numeric/decimal comparisons (`2>3`, `2>3.5`), long/short
  flags accept empty and non-empty `=value` (`--key=2`, `--key="2"`, `--regexp=""`), lowercase flagged commands
  (`git status --short --branch --untracked-files` before `then inspect the report.`) stay separate, and inline
  option-choice lists (`npm accepts --color=auto | --color=never` / `for plain output.`,
  `select --all | --none before running` / `the check again.`) reflow cleanly. Word-internal apostrophes (`It's`),
  backslash escapes (`\|`, `\>`, `my\ report.txt`, `\"`), and quoted spans (`"dev | prod"`, `"dev -u prod"`,
  `"release candidate.txt"`, `"out|debug.txt"`, `'compact | see report.pdf'`) are parsed once, keeping
  proportional-font pipelines (`| tee report.txt`, `| tee report.final.txt`, `| tee logs/report.txt`,
  `| tee "release candidate.txt"`, `| tee "out|debug.txt"`, `| scripts/sort`, `| "/usr/bin/sort"`,
  `| "scripts/sort" -u`, `| "Scripts/sort" -u`, `| "My Tool/sort" report.txt`, `| sort --key=2`,
  `| grep --regexp=""`) separate while reflowing capitalized and quoted UI choices
  (`Choose summary | report.pdf for`, `Choose "detailed" | "report/final.pdf" for`,
  `Choose summary \| tee report.txt for`, `choose summary | detailed for` / `all "dev | prod" jobs.` /
  `all "dev -u prod" jobs.`) in both OCR paths (`proportional-shell-pipelines`, `short-filename-choices`,
  `quoted-flag-pipes-and-choices`, `attached-redirect-and-key-flags`, `empty-flag-and-quoted-redirect`).
- **Multi-line Markdown escaping with CommonMark round-trip verification (`CaptureMarkdown.swift`):** Minimal
  escaping pairs emphasis/strikethrough (`*`, `_`, `~`), inline/reference links (`[...]()` and multiline
  `[first\nsecond]: url`), CommonMark §6.6 raw HTML (`<!-- ...\n2 < 3 -->`, `<span title=\nclass="unit">`), and
  continuation-line Setext `--` underlines across the full paragraph with its exact rendered line separator (`\\\n`
  or `<br>`). Whenever a paragraph, list item, heading, or table cell contains Markdown metacharacters, the
  rendered Markdown is also verified through Foundation's `AttributedString(markdown:options:)` (`.full`) against
  literal text parity and zero unintended inline/HTML/block intents (permitting consecutive `<br>` runs in table
  cells), falling back to Unicode-scalar ASCII punctuation escaping (handling multi-scalar grapheme clusters like
  `*️⃣` and `#️⃣`) if any edge case would consume text, leak backslashes, or create formatting
  (`multiline-markdown-delimiters`).

## Per-line ratios

Vision's list and table regions exclude their text from heading inference. The ratios are still reported
because those lines contribute to body medians. Source headings are h1/h2/h3; all other rows are body or structural.

### original

| Line | Role | H | A | G | S |
|---|---|---:|---:|---:|---:|
| Getting Started with Whole | h1 | 1.568 | 2.142 | 2.082 | 2.024 |
| Whole is a native macOS menu-bar utility suite. It reads the Mac's live sensors and explains the | body | 1.130 | 0.979 | 0.988 | 1.002 |
| result in plain language, so you always know how the machine is doing without opening five | body | 1.075 | 1.000 | 0.990 | 0.998 |
| different apps. | body | 0.990 | 0.997 | 1.052 | 1.046 |
| Installation | h2 | 0.991 | 1.438 | 1.605 | 1.529 |
| Install it from the release page, then open it once so it can register its login item. | body | 1.000 | 0.925 | 1.000 | 1.000 |
| • Download the latest release | structure | 0.748 | 1.055 | 1.048 | 1.014 |
| • Drag Whole into Applications, then open it from Launchpad or Spotlight | structure | 0.991 | 1.022 | 1.022 | 1.018 |
| • Grant Full Disk Access when asked | structure | 0.831 | 1.074 | 1.025 | 1.004 |
| Requirements | h3 | 0.908 | 1.420 | 1.217 | 1.182 |
| 1. macOS 26 or later | structure | 0.908 | 1.049 | 1.011 | 1.000 |
| 2. An Apple silicon Mac | structure | 0.915 | 1.016 | 1.010 | 1.001 |
| Comparison | h2 | 1.266 | 1.880 | 1.550 | 1.519 |
| That's all you need to know. Questions go to the issue tracker. | body | 1.099 | 0.978 | 0.999 | 1.008 |
| Tool | structure | 0.825 | 1.256 | 1.218 | 1.171 |
| Price | structure | 0.844 | 1.183 | 1.155 | 1.119 |
| Open source | structure | 0.947 | 1.255 | 1.072 | 1.059 |
| Whole | structure | 0.750 | 1.312 | 1.029 | 0.997 |
| Free | structure | 0.743 | 1.201 | 1.039 | 1.005 |
| Yes | structure | 0.743 | 1.311 | 1.072 | 1.033 |
| Example One | structure | 0.928 | 1.312 | 0.999 | 0.992 |
| $40/year | structure | 0.962 | 1.179 | 1.077 | 1.065 |
| No | structure | 0.825 | 1.748 | 1.216 | 1.169 |
| ¡Stat Menus | structure | 0.847 | 1.133 | 1.028 | 1.008 |
| $12 | structure | 0.908 | 1.456 | 1.164 | 1.136 |
| No | structure | 0.743 | 1.638 | 1.140 | 1.092 |

### georgia

| Line | Role | H | A | G | S |
|---|---|---:|---:|---:|---:|
| Getting Started with Whole | h1 | 1.700 | 2.387 | 2.321 | 2.250 |
| Whole is a native macOS menu-bar utility suite. It reads the Mac's live sensors and | body | 0.922 | 0.969 | 0.977 | 0.971 |
| explains the result in plain language, so you always know how the machine is doing | body | 1.107 | 0.988 | 0.976 | 0.988 |
| without opening five different apps. | body | 1.069 | 0.991 | 1.028 | 1.032 |
| Installation | h2 | 0.998 | 1.702 | 1.901 | 1.782 |
| Install it from the release page, then open it once so it can register its login item. | body | 1.000 | 0.907 | 0.981 | 0.983 |
| • Download the latest release | structure | 0.837 | 1.031 | 1.025 | 1.005 |
| • Drag Whole into Applications, then open it from Launchpad or Spotlight | structure | 1.215 | 1.021 | 1.021 | 1.039 |
| • Grant Full Disk Access when asked | structure | 0.916 | 1.054 | 1.007 | 0.997 |
| Requirements | h3 | 0.998 | 1.599 | 1.371 | 1.328 |
| 1. macOS 26 or later | structure | 1.077 | 1.037 | 1.000 | 1.007 |
| 2. An Apple silicon Mac | structure | 0.999 | 1.040 | 1.034 | 1.031 |
| Keep the original words even when this body text is bold. | body | 0.998 | 1.136 | 1.144 | 1.129 |
| Comparison | h2 | 1.164 | 2.118 | 1.747 | 1.678 |
| That's all you need to know. Questions go to the issue tracker. | body | 1.092 | 0.965 | 0.986 | 0.996 |
| Tool | structure | 0.915 | 1.370 | 1.329 | 1.280 |
| Price | structure | 0.831 | 1.146 | 1.119 | 1.086 |
| Open source | structure | 0.851 | 1.201 | 1.027 | 1.008 |
| Whole | structure | 0.777 | 1.252 | 0.982 | 0.959 |
| Free | structure | 0.665 | 1.121 | 0.970 | 0.934 |
| Yes | structure | 0.665 | 1.246 | 1.019 | 0.976 |
| Example One | structure | 0.805 | 1.201 | 0.916 | 0.904 |
| $40/year | structure | 0.748 | 1.121 | 1.025 | 0.993 |
| No | structure | 0.748 | 1.744 | 1.214 | 1.156 |
| item Two | structure | 0.814 | 1.000 | 0.927 | 0.915 |
| $12 | structure | 0.748 | 1.246 | 0.996 | 0.968 |
| No | structure | 0.748 | 1.619 | 1.127 | 1.082 |

### readme

| Line | Role | H | A | G | S |
|---|---|---:|---:|---:|---:|
| Getting Started with Whole | h1 | 1.584 | 2.022 | 1.972 | 1.929 |
| Whole is a native macOS menu-bar utility suite. It reads the Mac's live sensors and explains | body | 0.915 | 0.959 | 0.970 | 0.964 |
| the result in plain language, so you always know how the machine is doing without opening | body | 1.155 | 0.983 | 0.969 | 0.986 |
| five different apps. | body | 0.909 | 0.934 | 1.022 | 1.010 |
| Installation | h2 | 1.182 | 1.421 | 1.591 | 1.545 |
| Install it from the release page, then open it once so it can register its login item. | body | 1.008 | 0.900 | 0.977 | 0.980 |
| • Download the latest release | structure | 0.727 | 1.027 | 1.024 | 0.990 |
| • Drag Whole into Applications, then open it from Launchpad or Spotlight | structure | 1.000 | 1.000 | 1.003 | 1.002 |
| • Grant Full Disk Access when asked | structure | 0.915 | 1.044 | 1.000 | 0.991 |
| Requirements | h3 | 1.056 | 1.468 | 1.263 | 1.240 |
| 1. macOS 26 or later | structure | 1.000 | 1.042 | 1.008 | 1.007 |
| 2. An Apple silicon Mac | structure | 0.915 | 1.012 | 1.010 | 1.000 |
| Keep the original words even when this body text is bold. | body | 1.091 | 1.040 | 1.050 | 1.054 |
| Comparison | h2 | 1.227 | 1.843 | 1.525 | 1.492 |
| Tool | body | 0.818 | 1.286 | 1.251 | 1.199 |
| Price | body | 0.818 | 1.191 | 1.166 | 1.125 |
| Open source | body | 0.940 | 1.232 | 1.056 | 1.044 |
| Whole | body | 0.818 | 1.353 | 1.065 | 1.037 |
| Free | body | 0.741 | 1.222 | 1.061 | 1.023 |
| Yes | body | 0.727 | 1.353 | 1.110 | 1.064 |
| Example One | body | 0.910 | 1.306 | 0.998 | 0.989 |
| $40/year | body | 0.866 | 1.357 | 1.245 | 1.200 |
| No | body | 0.727 | 1.895 | 1.322 | 1.246 |
| ¡Stat Menus | body | 0.848 | 1.109 | 1.009 | 0.992 |
| $12 | body | 0.818 | 1.444 | 1.158 | 1.118 |
| No | body | 0.727 | 1.759 | 1.228 | 1.165 |
| That's all you need to know. Questions go to the issue tracker. | body | 1.008 | 0.954 | 0.977 | 0.980 |

### supplied

| Line | Role | H | A | G | S |
|---|---|---:|---:|---:|---:|
| Getting Started with Whole | h1 | 1.568 | 2.142 | 2.082 | 2.024 |
| Whole is a native macOS menu-bar utility suite. It reads the Mac's live sensors and explains the | body | 1.130 | 0.979 | 0.988 | 1.002 |
| result in plain language, so you always know how the machine is doing without opening five | body | 1.075 | 1.000 | 0.990 | 0.998 |
| different apps. | body | 0.990 | 0.997 | 1.052 | 1.046 |
| Installation | h2 | 0.991 | 1.438 | 1.605 | 1.529 |
| Install it from the release page, then open it once so it can register its login item. | body | 1.000 | 0.925 | 1.000 | 1.000 |
| • Download the latest release | structure | 0.748 | 1.055 | 1.048 | 1.014 |
| • Drag Whole into Applications, then open it from Launchpad or Spotlight | structure | 0.991 | 1.022 | 1.022 | 1.018 |
| • Grant Full Disk Access when asked | structure | 0.831 | 1.074 | 1.025 | 1.004 |
| Requirements | h3 | 0.908 | 1.420 | 1.217 | 1.182 |
| 1. macOS 26 or later | structure | 0.908 | 1.049 | 1.011 | 1.000 |
| 2. An Apple silicon Mac | structure | 0.915 | 1.016 | 1.010 | 1.001 |
| Comparison | h2 | 1.266 | 1.880 | 1.550 | 1.519 |
| That's all you need to know. Questions go to the issue tracker. | body | 1.099 | 0.978 | 0.999 | 1.008 |
| Tool | structure | 0.825 | 1.256 | 1.218 | 1.171 |
| Price | structure | 0.844 | 1.183 | 1.155 | 1.119 |
| Open source | structure | 0.947 | 1.255 | 1.072 | 1.059 |
| Whole | structure | 0.750 | 1.312 | 1.029 | 0.997 |
| Free | structure | 0.743 | 1.201 | 1.039 | 1.005 |
| Yes | structure | 0.743 | 1.311 | 1.072 | 1.033 |
| Example One | structure | 0.928 | 1.312 | 0.999 | 0.992 |
| $40/year | structure | 0.962 | 1.179 | 1.077 | 1.065 |
| No | structure | 0.825 | 1.748 | 1.216 | 1.169 |
| ¡Stat Menus | structure | 0.847 | 1.133 | 1.028 | 1.008 |
| $12 | structure | 0.908 | 1.456 | 1.164 | 1.136 |
| No | structure | 0.743 | 1.638 | 1.140 | 1.092 |

## Recovering dense numeric tables

The document pass normalizes predominantly dark backgrounds before recognition. Vision can omit small
headers, misread numeric suffixes or assign a row to a single cell. Whole keeps the proposed grid separate
from the recognized text boxes and evaluates `needsRetry` against that same original proposed geometry
before and after edge expansion (`includingEdges`, which guards cell indices, merged cells, and box
intersection before expanding only outer label edges). Healthy tables with consistent mixed unit, count
and percentage columns are skipped; legitimate crossing boxes, empty numeric cells, damaged numbers, and
inconsistent percentage suffixes still trigger retry. It checks up to eight proposals and retries at most
one rectangular grid under the existing capture deadline. Merged cells, grids over 256 cells and crops
over 3200 × 1800 pixels are excluded.

The retry uses `RecognizeTextRequest` at `.accurate` level with language correction off, lowering
`minimumTextHeightFraction` from `grid.image.height` (matching `TextRecognizer`) when a row's band height
falls below Vision's `1/32` cutoff so tables with ten or more rows stay readable without perturbing compact
grids. Pixel segmentation uses a robust sampled background rather than a single corner pixel, retaining
simpler grayscale ink sampling and rendering for untinted tables while using per-cell RGB contrast with seam
refinement and cell backdrops when opposite-polarity colored headers or highlighted cells are present. Row
bands fall back to per-row anchored windows when margins contain stray text, and column gutter searches are
constrained by both row height and median neighboring column widths. Each cell needs visible ink. It spaces
the original glyphs in memory and groups tiny header characters (digits or single-letter intact headers) so
Vision can read them together.

A whole-row or contiguous row-fragment observation can supply values only when its token count matches the
covered cells and it does not conflict with another fragment or with a numeric or unit-bearing single-cell
read. Intact text headers (`Q1`, `North`, `A/B/C`) are preserved verbatim while recovering damaged numeric
body rows (and damaged numeric headers are still repaired). For a single ambiguous Cyrillic glyph in a numeric header,
a grouped read must agree with at least two neighboring digits and the observed ink in each cell.
The repair checks label suffixes against collapsed row values and rejects conflicting units. An unclear
accented suffix needs supporting measurements from other cells with the same numeric format.

Conflicting numbers normally stop the repair. A complete row observation can corroborate a reread.
A missing percent sign misread as trailing digits requires a matching prefix, consistent row units and
ink counts. Dropping one extra fractional digit from a percentage also requires at least two matching
peers with similar measured widths and equal ink counts. This check is heuristic, especially with
proportional fonts. It cannot authorize shortening an integer percentage.

Only a verified table removes duplicate paragraphs and
list items that overlap the table bounds and fall within its row margin (preserving disjoint nearby captions
and list items), while retaining removed table lines in `typographyLines` so title-plus-table captures keep
their body-size baseline.

### Regression checks

The standard Swift Testing suite (`CaptureGridTests`) exercises label/unit preservation, conflicting
percentages and line-vs-single reads, intact text headers, healthy mixed columns, unexpanded dedup and
title-only typography retention, colored/narrow/margin-adjacent pixel grids, guarded edge expansion, and
retry request configuration without Vision. For a live check on a Mac with Vision, run
`WHOLE_TEST_VISION=1 swift test --package-path Packages/WholeKit --filter CaptureLiveGridTests`. It
renders four synthetic source tables in light and dark appearances with two margins each, a 12-row table
through the actual Vision retry path (`DocumentRecognizer.recognizeGrid` with band height below `1/32` of
`grid.image.height`), and a colored-header `Q1/Q2/Q3` table with title and tight caption, verifying TSV,
Markdown, HTML and switching back to text. No screen permission or personal note is needed. This
exercises the document path. The shortcut, timeout fallback, system pasteboard and actual destination
apps still require separate checks.
