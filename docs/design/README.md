# Whole design system

Use the [Swift gallery](../../App/Sources/Design/Gallery.swift) to see a control in context. Use the guides below to decide how it should behave. The shipped values come from [Tokens.swift](../../App/Sources/Design/Tokens.swift) and [WholeKit Design](../../Packages/WholeKit/Sources/WholeKit/Design/).

## Open the gallery

```sh
make gallery
make gallery PAGE=Agent SCHEME=dark
make gallery PAGE="Menu bar" SCHEME=light
```

The Debug gallery opens a separate window without a menu bar item or CLI socket. Search the sidebar by page, component or purpose. Switch corners and surface above the specimens. Close the window to quit the gallery.

| Gallery page | What to inspect | Guide |
| --- | --- | --- |
| Type | Rounded text, Geist Mono readouts and label contrast | [Typography](FOUNDATIONS.md#5-typography) |
| Color | Semantic colors, state fills and the four gauge gradients | [Color](FOUNDATIONS.md#6-color) |
| Controls | Capsules, segmented controls, keycaps, switches and focus | [Components](COMPONENTS.md) |
| Sections | Headers, footers, update notice, tips and segmented bars | [Popover grid](POPOVER.md#2-popover-structure) |
| Lists | File rows, shares, breadcrumbs and selection | [Disk](WINDOW.md#disk-analyzer) |
| States | Navigation, settings cards, banners, loading, errors and toasts | [Window](WINDOW.md) |
| Agent | The Agents cards and Settings selector with shared, isolated preferences | [Agent access](#agent-access) |
| Popover | Monitor, Network, Keep Awake, Disk and Quick Clean | [Popover](POPOVER.md) · [Tools and cleaning](TOOLS.md) |
| Free | Resource consumers and normal app quitting | [Consumers](POPOVER.md#consumers-drawer-apps-mode) |
| Sunburst | Disk arcs, selection and view switching | [Disk](WINDOW.md#disk-analyzer) |
| Onboarding | Permission states, guide and transitions | [Onboarding](WINDOW.md#onboarding) |
| Capture | Capture overlay, shortcut recorder, toast and tool guides | [Quick Capture](WINDOW.md#quick-capture) |
| Menu bar | Activity chips, positions, preview and settings | [Status item](POPOVER.md#menu-bar-item) |

## Working rules

- Give each fact one place. Show unavailable values as a dash and leave gaps in charts. [Data and privacy](DATA-NEEDS.md) describes the source for each surface.
- Align text to the content edge and highlights to the surface edge. Use `PanelGrid`, `WindowGrid` and `WholeMetrics`. Derive inner corners from the enclosing shape.
- Use `WholeType` for words and `Text(mono:_:)` for structured readouts. Use a semantic `WholeColors` role for a mark and a tested text step for colored words. Keep the low-space value and “available” together.
- Reuse the bottom bar’s interaction rules. Keep icon and label spacing stable. Hover brightens the label. Selection moves one background. Keyboard and pointer share the same state. Use [the existing controls](COMPONENTS.md#appearance-and-concentric-corners).
- Draw materials through [Surface.swift](../../App/Sources/Design/Surface.swift). Use [WholeMotion](../../App/Sources/Design/Motion.swift) and check [reduced motion](FOUNDATIONS.md#8-motion). Inspect transitions midway as well as at rest.

## Agent access

Choose **Supervised** or **Full access** under the disk prompt on **Agents** or in **Settings → Permissions → Your Agent**. Both controls share one preference. Switching to Full access opens the warning. Cancel or Escape returns to Supervised. Return does not grant access. Confirming with **Don’t ask again** suppresses future warnings. In the gallery, **Reset to Supervised** resets both choices.

The setting changes the next cleanup prompt copied from Disk or Agents. Copy again after changing modes. The other three prompts stay the same. It grants no macOS permissions. The [agent workflow](../CLI.md#agent-cleanup-workflow) explains what happens after the user pastes the prompt.

## Keep the website in sync

[Whole’s public site](https://whole.paolo.sh/) serves the static contents of `Landing/dist`. A PR push alone does not publish that directory. Run these commands from the app checkout. If the site is in another checkout, set `export LANDING=/absolute/path/to/whole-website/Landing` first.

```sh
make design-sync     # write design.css
make design-check    # compare the export and run the WebKit demo tests
make design-live     # compare production design.css to this checkout
```

The [exporter](../../scripts/design/main.swift) compiles against the same Swift tokens and WholeKit as the app. It resolves standard light and dark colors, samples all ticks of the heat, Awake, download and upload gauges, and exports panel width, radius and selection opacity. The website uses those properties in the demo and feature cards. The exporter also checks the chat palette in [visuals.html](../../Skills/whole/assets/visuals.html). Commit the generated CSS with any related website edits.

Without a website checkout, lint still verifies the chat palette. When `Landing` is present, `make lint` includes the local comparison and WebKit tests. For separate checkouts, run the explicit comparison before publishing. Use the reviewed macOS 27 appearance for exports. Check unexpected system color changes before refreshing the snapshot.

**Manual checks still matter.** Compare the gallery, the live SwiftUI surface, the website demo and its matching feature card at phone and desktop widths. Check both schemes, both app surfaces and corner styles, keyboard navigation, disabled states and reduced motion. Typography, illustrations, spacing outside the exported metrics, copy and animation still need human review. Keep website examples synthetic.

**Publishing.** Stage only the committed `Landing/dist` files in a clean directory. Confirm the Vercel project is `whole` and its domain is `whole.paolo.sh`. Deploy that static directory to production when requested, then run `make design-live` and verify the assets served at the custom domain. The production comparison is read-only.

## Reference map

[Foundations](FOUNDATIONS.md) covers principles, type, color, charts and motion. [Components](COMPONENTS.md) covers the shared controls. [Popover](POPOVER.md), [tools](TOOLS.md) and [window](WINDOW.md) describe their use. [Design history](DECISIONS.md) preserves rejected alternatives and references. Numbered sections retain their original identifiers for older links and source comments.
