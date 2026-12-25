import CoreGraphics

/// Geometry thresholds measured on the synthetic pages in docs/research/QUICK-CAPTURE.md.
enum CaptureThresholds {
    /// QUICK-CAPTURE.md § Round-five checks: cold recognition falls back after two seconds.
    static let documentTimeout: Duration = .seconds(2)
    /// QUICK-CAPTURE.md § Round-five checks: hung requests relinquish warmup ownership after a minute.
    static let warmupLifetime: Duration = .seconds(60)
    /// QUICK-CAPTURE.md § XY-cut: half-height visual rows.
    static let sameLineOverlap: CGFloat = 0.5
    /// QUICK-CAPTURE.md § XY-cut: reject the 0.001–0.003 ragged-edge slits.
    static let horizontalGapLines: CGFloat = 0.5
    /// QUICK-CAPTURE.md § Round-six checks: side stacks share most of the shorter column's height.
    static let gutterSpan: CGFloat = 0.65
    /// QUICK-CAPTURE.md § Round-six checks: two rows of labels are insufficient evidence of page columns.
    static let gutterStackLines: Int = 3
    /// QUICK-CAPTURE.md § Round-eight checks: same-line fragment merge gap limit outside a paragraph's X-span.
    static let fragmentMaxGapLines: CGFloat = 1.5
    /// QUICK-CAPTURE.md § Size estimate: S gives glyph height one tenth of the weight.
    static let headingHeightWeight: CGFloat = 0.1
    /// QUICK-CAPTURE.md § Size estimate: composition-corrected advance dominates S.
    static let headingAdvanceWeight: CGFloat = 0.9
    /// QUICK-CAPTURE.md § Size estimate: minimum proportional advance G.
    static let headingAdvance: CGFloat = 1.18
    /// QUICK-CAPTURE.md § Heading levels: enough for a line the size of another heading.
    static let headingPeerAdvance: CGFloat = 1.11
    /// QUICK-CAPTURE.md § Size estimate: minimum combined size S.
    static let headingSize: CGFloat = 1.16
    /// QUICK-CAPTURE.md § Size estimate: same-level size tolerance.
    static let headingLevelRatio: CGFloat = 1.12
    /// QUICK-CAPTURE.md § Heading levels: sizes of one level stay closer than this, and levels are further apart.
    static let headingLevelGap: CGFloat = 1.1
    /// QUICK-CAPTURE.md § Cells: a bold header row at its cells' size.
    static let boldHeaderSize: CGFloat = 1.35
    /// QUICK-CAPTURE.md § Size estimate: ordinary heading line limit.
    static let headingLines: Int = 2
    /// QUICK-CAPTURE.md § Size estimate: short heading limit.
    static let headingCharacters: Int = 120
    /// QUICK-CAPTURE.md § Text and clipboard: duplicate regions cover most of a line.
    static let coveredArea: CGFloat = 0.8
    /// QUICK-CAPTURE.md § Text and clipboard: nested Vision lists must shrink.
    static let nestedRegionArea: CGFloat = 0.9
    /// QUICK-CAPTURE.md § Round-six checks: repeated full prose lines vary by at most four glyph advances.
    static let wrapEdgeGlyphs: CGFloat = 4
    /// QUICK-CAPTURE.md § Round-seven checks: split paragraph step stays within 1.25× internal pitch (TOC links are ≥1.32×).
    static let paragraphMergePitchRatio: CGFloat = 1.25
    /// QUICK-CAPTURE.md § Languages: line steps inside one paragraph vary by glyph boxes, not by spacing.
    static let paragraphSamePitchRatio: CGFloat = 1.12
    /// QUICK-CAPTURE.md § Languages: letter widths agree within 5% across lines of one size.
    static let sameSizeAdvance: CGFloat = 1.05
    /// QUICK-CAPTURE.md § Round-five checks: Redis padding at 0, 8, 16 and 24 px.
    static let contextInsetLines: CGFloat = 4
    /// QUICK-CAPTURE.md § Text and clipboard: larger fallback gaps keep paragraphs.
    static let paragraphGapRatio: CGFloat = 1.8
    /// QUICK-CAPTURE.md § Text and clipboard: tolerate wrap indentation in OCR rows.
    static let fallbackIndentLines: CGFloat = 2
    /// QUICK-CAPTURE.md § Tables without a grid: normalized OCR alignment tolerance.
    static let coordinateTolerance: CGFloat = 0.008
    /// QUICK-CAPTURE.md § Text and clipboard: nested list indentation tolerates OCR jitter.
    static let listIndentHeight: CGFloat = 0.4
    /// QUICK-CAPTURE.md § Round-five checks: group numbered peers before sequences.
    static let parentIndentTolerance: CGFloat = 0.015
    /// QUICK-CAPTURE.md § Text and clipboard: children sit to the right of a parent.
    static let childIndent: CGFloat = 0.01
    /// QUICK-CAPTURE.md § Tables without a grid: consecutive rows remain close.
    static let gridPitchLines: CGFloat = 3.5
    /// QUICK-CAPTURE.md § Tables without a grid: bounded wrapped descriptions.
    static let gridCellLines: Int = 6
    /// QUICK-CAPTURE.md § Tables without a grid: short label limit.
    static let gridLabelCharacters: Int = 60
    /// QUICK-CAPTURE.md § Tables without a grid: short label word limit.
    static let gridLabelWords: Int = 6
    /// QUICK-CAPTURE.md § Tables without a grid: wrapped description character limit.
    static let gridCellCharacters: Int = 400
    /// QUICK-CAPTURE.md § Tables without a grid: wrapped description word limit.
    static let gridCellWords: Int = 70
    /// QUICK-CAPTURE.md § Tables without a grid: stay below half a column separation.
    static let gridSeparationTolerance: CGFloat = 0.45
    /// QUICK-CAPTURE.md § Tables without a grid: centered headers need four glyph advances.
    static let gridGlyphTolerance: CGFloat = 4
    /// QUICK-CAPTURE.md § Round-five checks: Georgia's Tool box reaches 1.22 times the grid median.
    static let distinctTextHeightRatio: CGFloat = 1.3
    /// QUICK-CAPTURE.md § Tables without a grid: single-line row pitch tolerance.
    static let gridPitchRatio: CGFloat = 1.8
    /// QUICK-CAPTURE.md § Monospaced text: shorter lines say little about their font.
    static let monospaceColumns: Int = 8
    /// QUICK-CAPTURE.md § Monospaced text: fewer lines could share a width by chance.
    static let monospaceLines: Int = 3
    /// QUICK-CAPTURE.md § Monospaced text: code measures up to 0.014, and stays under half of its shape deviation.
    static let monospaceSpread: CGFloat = 0.02
    /// QUICK-CAPTURE.md § Monospaced text: lines whose characters count as equally wide.
    static let monospaceTolerance: CGFloat = 0.035
    /// QUICK-CAPTURE.md § Rows Vision leaves out: ink may be this many columns narrower than its text (its margins).
    static let monospaceMisfit: CGFloat = 0.95
    /// QUICK-CAPTURE.md § Monospaced text: columns a line's start may be off its grid.
    static let monospaceGrid: CGFloat = 0.4
    /// QUICK-CAPTURE.md § Monospaced text: how much letter shapes vary between lines of code; prose stays under 0.01.
    static let monospaceShapes: CGFloat = 0.015
    /// QUICK-CAPTURE.md § Monospaced text: rows that are blank, short or unread inside one block.
    static let monospaceGapLines: CGFloat = 5
    /// How many rows down a new section of monospaced text starts.
    static let sectionStep: CGFloat = 1.25
    /// How far a blank row of code can be from a whole row.
    static let blankRowTolerance: CGFloat = 0.12
    /// How many characters apart a sentence and the inline code in it can be, with the space and the code's padding.
    static let inlineGapGlyphs: CGFloat = 2.5
    /// How much taller than inline code the text around it can be read.
    static let inlineHeightRatio: CGFloat = 1.7
    /// QUICK-CAPTURE.md § Languages: line pitch, in line heights, of a paragraph reported line by line.
    static let singleLinePitch: CGFloat = 1.4
    /// QUICK-CAPTURE.md § Tables without a grid: permit slight OCR cell overhang.
    static let gridCellOverlap: CGFloat = 0.25
}
