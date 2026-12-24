# Research: General Clean coverage across Mac profiles

> Cache evidence and synthetic checks. The [roadmap](../ROADMAP.md) has the current scope. See the [agent trials](../../Spikes/CleanAgent/README.md) for current evaluation.

> Research done 2026-12-15. Tracking issue: #119 (under #106).
> Builds on [CLEANING.md](CLEANING.md), [CLEAN-PLAN-API.md](CLEAN-PLAN-API.md), and `Rules/catalog.json`.
> **Methodological boundary:** This document is independent of any single Mac. It contains no personal disk scans,
> no private file names, and no real-home measurements. Verified primary-source facts are separated from product
> hypotheses throughout.

## Cache discovery and Quick Clean, 2026-12-16

[Apple's cache guidance](https://developer.apple.com/documentation/foundation/using-the-file-system-effectively)
describes what apps should store there. A path alone cannot establish that an app followed it.
Whole uses standard locations as read-only evidence.
[Discord's instructions](https://support.discord.com/hc/en-us/articles/31623498041623-Discord-Troubleshooting-Guide)
identify web caches outside Library/Caches. [Electron](https://www.electronjs.org/docs/latest/api/app/)
places these alongside persistent session state. Limit Quick Clean to reviewed owners and
exact web and shader cache leaves. Keep profile roots, cookies, service workers, extension packages and
databases. Unknown owners may have the same layout and remain discovery only. No wildcard deletion.

Chromium also keeps compiled GPU shaders outside Library/Caches. Read from upstream `main` on 2026-12-16:

- Each on-disk session has [`GPUCache`, `DawnWebGPUCache` and `DawnGraphiteCache`](https://github.com/chromium/chromium/blob/main/gpu/ipc/common/gpu_disk_cache_type.cc)
  in its [partition folder](https://github.com/chromium/chromium/blob/main/content/browser/storage_partition_impl.cc),
  which is the profile for the default session.
- The user data folder has [`ShaderCache`, `GrShaderCache`, `GraphiteDawnCache` and `GPUPersistentCache`](https://github.com/chromium/chromium/blob/main/chrome/browser/chrome_content_browser_client.cc).
  [Persistent cache](https://github.com/chromium/chromium/blob/main/components/persistent_cache/README.md) entries
  may be evicted at any point, so losing them is expected.
- Electron puts [the same four](https://github.com/electron/electron/blob/main/shell/browser/electron_browser_client.cc)
  in `sessionData`, which defaults to the app's user data folder.

A missing shader is compiled again. These leaves are literal, and each needs its owner's bundle ID, executable,
helper and `SingletonLock` guard or the catalog fails to load. Other partitions, extension storage, guest profiles,
service workers and `component_crx_cache` stay out. Brave, Arc, Edge and Helium are assumed to keep Chromium's folder
names. If one doesn't, its rule matches nothing there.

Three Electron owners were added from their own source: [GitHub Desktop](https://github.com/desktop/desktop/blob/development/app/package.json), [VSCodium](https://github.com/VSCodium/vscodium/blob/master/prepare_vscode.sh) and
[Element](https://github.com/element-hq/element-web/blob/develop/apps/desktop/element.io/release/build.json).
Helium (`net.imput.helium`) was checked against its installed bundle and [Chromium](https://chromium.googlesource.com/chromium/src/+/e25c04d02eb0d12a48e506dc82df9c421f8203a7/chrome/app/theme/chromium/BRANDING)
against upstream branding.

[ccache's manual](https://ccache.dev/manual/latest.html#_cache_dir) identifies the standard macOS location.
Its [local storage implementation](https://github.com/ccache/ccache/blob/master/src/ccache/storage/local/localstorage.cpp)
uses lowercase hexadecimal directories. Match only the 16 first-level shards. Leave the root, configuration,
temporary files, legacy `~/.ccache` and custom paths alone. Active compiler and build processes block the rule.
A later build can recompile missing objects. Reassess the layout before adopting a new cache format.

[Mozilla's sccache](https://github.com/mozilla/sccache/blob/main/docs/Local.md) documents a dedicated
default macOS compiler cache. Skip active build tools and ignore custom locations. Leave
[Gradle](https://docs.gradle.org/current/userguide/directory_layout.html) to its own retention policy
and locks. Leave temporary trees and [purgeable space](https://support.apple.com/guide/disk-utility/dskutl1005/mac)
to macOS. Neither is an additional Safe byte estimate.

## 1. Problem statement & current baseline (verified)

**Evidence from `Rules/catalog.json` and [CLEAN-PLAN-API.md](CLEAN-PLAN-API.md):**

- The shipped catalog currently contains **35 rules after family expansion**:
  - **30 Safe (`delete`) rules:** `vscode-cache`, `pip-cache`, `yarn-cache`, `npm-cache`, `go-build-cache`,
    `chrome-cache`, `brave-cache`, `arc-cache`, `edge-cache`, `firefox-cache`, `xcode-derived-data`, `xcode-products`,
    `xcode-cache`, `xcode-device-support`, `discord-web-cache`, `slack-web-cache`, `code-web-cache`, `sccache`, `ccache`,
    `cursor-web-cache`, `obsidian-web-cache`, `claude-web-cache`, `postman-web-cache`, `signal-web-cache`, `linear-web-cache`,
    `vscodium-web-cache`, `github-desktop-web-cache`, `element-web-cache`, `helium-cache` and `chromium-cache`.
  - **5 Review (`reportOnly`) rules:** `user-logs`, `unavailable-simulators`, `simulator-runtimes`, `docker`, `trash`.
  - **0 actionable Review (`trash`) rules** (Review work retired).
- `CleanPlan` already tracks per-rule coverage (`complete`, `unreadable`, `needsPermission`, `incomplete`) and represents
  unknown sizes as `null` rather than `0`.
- However, on a non-developer Mac—or on any Mac where the user's browser is open, Full Disk Access is absent, or major
  storage sits in user downloads, media, games, or cloud folders—two honesty gaps appear:
  1. `totals.eligible.reviewBytes == 0` and `totals.eligible.reviewItems == 0` can read like "0 B of reviewable clutter"
     when the real state is **"no actionable Review (`trash`) rules are active in this catalog yet."**
  2. When Safe rules match nothing because the owning app is running (blocked as `appRunning`) or because Whole lacks
     permission (`needsPermission`) or has no rule for the user's dominant storage families, a bare `0 B` summary hides
     *why* Clean offered nothing.

## 2. Findings

Read on 2026-12-15. General lessons are in [CLEANING.md](CLEANING.md).

### 2.1 Apple Storage settings
- **Source:** Apple Support, *Change Storage settings on Mac* (macOS 27 Golden Gate User Guide),
  <https://support.apple.com/guide/mac-help/change-storage-settings-mchl3d437fbc/mac>.
- **Verified capabilities & boundaries:**
  - **Documents** gives users direct pivots for **Large Files**, **Downloads**, and a **File Browser** (sorted by Name,
    Kind, Last Accessed, or Size). It covers home-folder files outside managed libraries (such as PDFs, Pages documents,
    and AirDropped media).
  - **Managed app categories** are kept separate because the owning app or macOS owns their internal structure:
    **Applications**, **iCloud Drive** (including synced Desktop/Documents), **iOS files** (backups and firmware),
    **TV / Music / Books / Podcasts** (re-downloadable purchases), **Mail** (emails and attachments), **Messages**
    (conversations and attachments), **Music Creation** (GarageBand, Logic, MainStage), **Photos** (System Photo Library),
    and **Trash** (excluding iCloud Drive deletions).
  - **Non-deletable totals:** **Other Users & Shared**, **macOS**, and **System Data** (logs, caches, VM files, temporary
    files, fonts, app support files, plug-ins) only report totals; Apple explicitly states users cannot manage System Data
    directly there and should use Finder or the owning third-party apps for data outside the listed categories.
- **Takeaway for Whole:** Broad Mac coverage is not just "more cache paths." Most everyday storage lives in Downloads,
  large user files, Trash, and app-managed libraries where manual/owning-app guidance or a Disk analyzer is the right
  boundary.

### 2.2 Browser macOS cache & profile layout verification (verified 2026-12-15)
- **Chromium (`chrome-cache`, `brave-cache`, `arc-cache`, `edge-cache`):**
  - **Sources:** Chromium `docs/user_data_dir.md` (<https://chromium.googlesource.com/chromium/src/+/main/docs/user_data_dir.md>),
    `chrome/common/chrome_paths_mac.mm` (<https://chromium.googlesource.com/chromium/src/+/main/chrome/common/chrome_paths_mac.mm>),
    `chrome/common/chrome_constants.cc` (<https://chromium.googlesource.com/chromium/src/+/main/chrome/common/chrome_constants.cc>),
    and `chrome/browser/chrome_content_browser_client.cc` (<https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/chrome_content_browser_client.cc>).
  - On macOS, Chromium's `GetUserCacheDirectory` maps a profile directory under `~/Library/Application Support/<Vendor>/<Profile>`
    to `~/Library/Caches/<Vendor>/<Profile>`, storing the regenerable HTTP disk cache in `Cache` (`kCacheDirname`) and
    compiled V8/Wasm bytecode cache in `Code Cache` (`GetGeneratedCodeCacheSettings`), while keeping persistent profile
    state, cookies, sessions, extensions, and `SingletonLock` under `~/Library/Application Support/`.
  - Existing Chrome (`Google/Chrome`), Brave (`BraveSoftware/Brave-Browser`), and Arc (`Arc/User Data`) rules match this
    upstream layout with closed `{chromiumProfile}` (`Default`, `Profile 1`–`Profile 9999`) and `SingletonLock` checks.
- **Microsoft Edge Stable (`edge-cache`):**
  - **Sources:** Microsoft Learn *Deploy Microsoft Edge on macOS* (<https://learn.microsoft.com/en-us/deployedge/deploy-edge-macos>)
    and *Microsoft Edge Browser Policy Documentation* (`UserDataDir`, `DiskCacheDir`:
    <https://learn.microsoft.com/en-us/deployedge/microsoft-edge-policies#userdatadir>,
    <https://learn.microsoft.com/en-us/deployedge/microsoft-edge-policies#diskcachedir>).
  - Verified Stable macOS layout: bundle ID `com.microsoft.edgemac` (distinct from enterprise policy preference domain
    `com.microsoft.Edge`), executable `Microsoft Edge` (`/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge`),
    user data directory and `SingletonLock` under `~/Library/Application Support/Microsoft Edge`, and Chromium-mapped
    profile caches at `~/Library/Caches/Microsoft Edge/{chromiumProfile}/Cache` and
    `~/Library/Caches/Microsoft Edge/{chromiumProfile}/Code Cache`.
  - **Explicitly excluded:** Edge preview channels (`Microsoft Edge Beta`, `Microsoft Edge Dev`, `Microsoft Edge Canary`),
    app-level `~/Library/Caches/com.microsoft.edgemac`, `Guest Profile` / `System Profile`, sibling profile storage
    (`Service Worker`, `IndexedDB`, `Storage`), and all `~/Library/Application Support/Microsoft Edge` profile data except the
    shader caches listed above.
- **Firefox (`firefox-cache`):**
  - **Source:** Mozilla `startupcache/StartupCache.cpp` (<https://searchfox.org/mozilla-central/source/startupcache/StartupCache.cpp>).
  - Verified macOS local profile cache directory (`ProfLD` / `NS_APP_USER_PROFILE_LOCAL_50_DIR`):
    `~/Library/Caches/Firefox/Profiles/{firefoxProfile}/cache2` and `startupCache`, separate from roaming profile data in
    `~/Library/Application Support/Firefox/Profiles/`.
- **Safari (not added as Safe):**
  - Safari's cache lives inside its macOS sandbox container (`~/Library/Containers/com.apple.Safari/...`), which is a
    TCC-protected root (`ProtectedRoots.standard` / `CleanRulePolicy.isPrivate`); adding a Safe rule there would violate
    Whole's no-TCC-prompt and private-root invariants.

### 2.3 Local build & package cache verification (verified 2026-12-15)
- **Go build cache (`go-build-cache`):**
  - **Sources:** Go `cmd/go` build and test caching (<https://pkg.go.dev/cmd/go#hdr-Build_and_test_caching>) and
    `os.UserCacheDir` (<https://pkg.go.dev/os#UserCacheDir>).
  - On macOS, `os.UserCacheDir()` returns `$HOME/Library/Caches` and default `GOCACHE` is `~/Library/Caches/go-build`.
    Whole matches only the 256 two-digit lowercase hexadecimal shard names created by [Go’s disk cache](https://go.dev/src/cmd/go/internal/cache/cache.go). The root, metadata and fuzzing inputs stay in place.
    On 2026-12-16 Go 1.27.4 on macOS built and ran a small program with a temporary home and cache, offline.
    Moving all 256 shards aside and rebuilding recreated all 256 and ran the program with identical output.
    A sentinel under `fuzz/` survived. This tests regeneration separately from Whole's fake-home disposal test.
    The root stores compiled packages, test/vet results, `trim.txt`, `README`, and optional generated fuzz corpus under
    `fuzz/` (seed corpus and failing inputs live in project `testdata/fuzz/`, not `GOCACHE`). No symlinks or hardlinks
    into user projects, normal user permissions (`0755`/`0644`), and not TCC-protected.
  - **Process guards:** exact `go` plus versioned `go1.` family prefix (avoiding `"go"` prefix false positives on
    unrelated apps like `Google Chrome` or `gotop`), `gopls`, toolchain helpers (`compile`, `link`, `cgo`, `asm`, `vet`,
    `cover`), `dlv`, and `golangci-lint`.
  - **Explicitly excluded:** Go module cache (`GOMODCACHE`, default `~/go/pkg/mod`, read-only `0444`/`0555` permissions)
    and Go telemetry/config (`~/Library/Application Support/go`).
- **npm content-addressable cache (`npm-cache`):**
  - **Sources:** npm CLI `npm-cache` (<https://docs.npmjs.com/cli/v11/commands/npm-cache>) and `cacache`
    (<https://github.com/npm/cacache>).
  - On macOS/POSIX, npm's default cache root is `~/.npm`, and its opaque, Subresource-Integrity-verified HTTP/tarball
    cache lives in `~/.npm/_cacache`. npm extracts independent copies into `node_modules` (no hardlinks/symlinks from
    projects into `_cacache`), and `~/.npm` is not TCC-protected. Unreadable root-owned entries from historical
    `sudo npm` fail closed/skip without privilege escalation.
  - **Offline recovery, 2026-12-16:** npm 10.9.8 installed a generated local tarball. With the cache moved
    aside, Node still loaded the installed dependency and npm repopulated and verified its content cache.
    A sentinel under `_npx` survived. This does not show that an unavailable registry package can be fetched again.
    Run both probes with [regeneration.py](../../Spikes/CleanCoverage/regeneration.py) using
    `python3 -I Spikes/CleanCoverage/regeneration.py`. They use temporary homes and never invoke Whole.
  - **Policy & mixed-data boundary:** `CleanRulePolicy.roots` pins `.npm/_cacache` specifically (never `~/.npm`), and
    `.npm/_npx` and `.npm/_logs` are also listed in `CleanRulePolicy.notSafe`, structurally preventing any rule from
    reaching `_npx` tools, `_logs`, `_locks`, or sibling state files.
  - **Process guards:** `family: ["node", "npm", "npx", "corepack"]` (covering `node`, which executes `npm`/`npx`/
    `corepack` on macOS, plus wrapper binaries).
- **Rejected / deferred families (not added as Safe):**
  - **Homebrew (`~/Library/Caches/Homebrew`, `downloads/`):** top-level symlinks in `~/Library/Caches/Homebrew/` point
    into `downloads/`, the root mixes `api/`, `bootsnap/`, `locks/`, and `portable-ruby-*` bottles, and `brew` `exec`s
    vendored `ruby`, making process guarding imprecise.
  - **`uv` (`~/Library/Caches/uv`):** upstream docs (<https://docs.astral.sh/uv/concepts/cache/>) note link/clone modes
    into virtual environments and warn that direct removal / `uv cache clean` can break installed environments in
    hardlink/link modes (recommending `uv cache prune`).
  - **`pnpm` (`~/Library/pnpm/store`, `~/Library/Caches/pnpm`) and `bun` (`~/.bun/install/cache`):** content-addressable
    stores use hardlinks/`clonefile` into `node_modules` and sit beside `dlx` or global binaries (`~/.bun/bin`).
  - **Cargo (`~/.cargo/registry/cache`):** The Cargo Book (<https://doc.rust-lang.org/cargo/guide/cargo-home.html>)
    documents `$CARGO_HOME` internal layout as unstabilized, uses `.package-cache` outside `registry/cache`, and
    `~/.cargo` also stores `credentials.toml`, `config.toml`, and installed `bin/` binaries.

---

## 3. Cross-profile fake-home checks

All acceptance checks below run against **synthetic fake-home fixtures** (never a real user home, no personal data).
Every profile must be tested under both **FDA granted** and **FDA denied** (confirming zero macOS permission prompts),
and with relevant apps both **running** and **closed**.

| Profile | Synthetic fake-home fixture contents | Current baseline (17-rule catalog) | Must stay untouched (`Never` / `reportOnly` / skipped) | Key acceptance assertions |
|---|---|---|---|---|
| **1. Everyday** | Closed & running Chrome/Firefox caches; Safari cache; `~/Downloads` with 120-day `.dmg` installer & PDF + 5-day file; `~/.Trash` with files; `~/Library/Logs`; `~/Pictures/Photos Library.photoslibrary`; `~/Library/Application Support/MobileSync/Backup` (2 backups); no Xcode/dev tools. | Only Chrome/Firefox cache (if closed) in Safe; `user-logs` & `trash` in `reportOnly`; Review (`trash`) shows 0 items / 0 B with no explanation of missing rules. | 5-day Downloads item (`tooRecent`); Photos library (`Never`); iOS backups (`Never`); Trash (`reportOnly`, Finder instructions only); open browser (`appRunning`). | (a) No misleading `0 B` for Review before #46; (b) open browser reported as skipped/blocked, never deleted; (c) FDA denied yields `needsPermission` on protected roots with zero prompts; (d) Downloads names redacted in logs/summaries. |
| **2. Office / student** | `~/Documents` & `~/Desktop` with large PDFs/decks; `~/Downloads` with 100-day slides/archives; Chromium/Firefox caches; Slack/Zoom/Teams-style cache dirs (one with a live UNIX socket or running process); `~/.Trash`; `~/Library/Logs`. | At most browser cache (if closed) in Safe; `~/Documents` & `~/Desktop` untouched (good); Review (`trash`) empty. | `~/Documents` and `~/Desktop` (`Never` for Clean rules); cache dirs holding UNIX domain sockets or active locks; running apps (`appRunning`); `user-logs` & `trash` (`reportOnly`). | (a) Zero items ever proposed from `~/Documents` or `~/Desktop`; (b) cache folder with a UNIX socket or running process is skipped/blocked and named honestly; (c) unknown process state blocks (`processUnknown`). |
| **3. Creative** | Large media in `~/Movies` and `~/Music`; large exported `.mov`/`.zip` (>50 MB, 45 days old) in `~/Exports` (outside Never roots); `~/Pictures` photo library; creative app cache folder (simulated running vs closed); `~/Downloads` with old stock assets. | Safe = 0 B (no dev tools, no creative cache rules); Review (`trash`) = 0 items; `user-logs` & `trash` only. | `~/Pictures` / Photos library (`Never`); `~/Movies` & `~/Music` managed libraries (guidance only, never Safe); recent exports (<30 days) or open media files (`tooRecent` / open-file block). | (a) Large `~/Movies`/`~/Music` files are never auto-ticked or Safe-deleted; (b) `#46` large-file rule respects 30-day age (later of mtime and date added) and open-file guard; (c) Disk analyzer remains the path for exploring media folders. |
| **4. Gaming** | Large game bundle in `/Applications/ExampleGame.app`; Steam library in `~/Library/Application Support/Steam/steamapps` (multi-GB); 110-day `.dmg` game installer in `~/Downloads`; browser cache; `~/.Trash`. | Safe = browser cache only (if closed); Steam and `/Applications` invisible to Clean; Review (`trash`) = 0. | `~/Library/Application Support/Steam` (never deleted by Clean rules); `/Applications/*.app` internals (`Never`; full app removal belongs to M5 Uninstaller, not Clean). | (a) Steam library is never matched by Safe or Review file rules (excluded under `~/Library`); (b) `.app` bundle internals are always refused; (c) old `.dmg` installer in `~/Downloads` is Review (`trash`), never Safe. |
| **5. Developer** | Xcode DerivedData, Products, Cache, 4 versions of iOS DeviceSupport, 45-day `.xcarchive`; unavailable simulators & runtimes (faked `simctl` JSON); Docker marker; `pip`/`yarn`/`npm`/`go-build`/`vscode` caches + excluded `go/pkg/mod`, `.npm/_npx`, `.npm/_logs`, `Homebrew`; stale project (`node_modules` + `package.json`, 45 days old, untracked) and active project (5 days old) and git-tracked artifact. | 30 Safe rules cover Xcode/VSCode/pip/Yarn/npm/Go build/browsers (including Edge); `reportOnly` covers logs, simulators, Docker, Trash; DeviceSupport keeps newest 2; Archives & `node_modules` uncovered until #46/#47. | Newest 2 DeviceSupport versions (`keptNewest`); active project (`tooRecent`); git-tracked artifact or `.git`/keypair inside artifact; running Xcode (`appRunning`); Docker/simulators/logs (`reportOnly`); `~/.claude` (`Never`). | (a) Open Xcode/browser blocks its rules and reports why; (b) `simctl` missing/timeout yields `null` size with reason, never `0`; (c) `#46` does not descend into `#47` marker folders; (d) `clean safe` never touches Archives or `node_modules`. |
| **6. Cloud-heavy** | `~/Library/Mobile Documents` (iCloud Drive) with placeholder files; `~/Library/CloudStorage/GoogleDrive-fake` and `OneDrive-fake` with online-only placeholders; synced `~/Documents`/`~/Desktop`; browser caches; `~/Downloads` with local old file. | Safe = browser cache only (if closed); `Mobile Documents` already in Never; `CloudStorage` not targeted by current templates. | `~/Library/Mobile Documents` (`Never`); `~/Library/CloudStorage/*` (excluded from discovery and never hydrated/materialized); `~/Documents` & `~/Desktop` (`Never`). | (a) Planning and measuring perform **zero** reads that materialize/hydrate online-only placeholders in `Mobile Documents` or `CloudStorage`; (b) no `CloudStorage` item ever appears in Safe or Review plans; (c) FDA denied causes zero prompts. |

---

### Real tool caches through the engine

On 2026-12-16 the first full Go build exposed an incomplete preview. Repeating the explanation for
each shard consumed the 256 KiB rule budget after 247 of 256 folders. A shorter explanation let all
256 fit without changing the cap. The default suite tests this layout without requiring Go.

For an offline integration run with Go, npm and Node on PATH, use
`WHOLE_TOOL_RECOVERY=1 swift test --package-path Packages/WholeKit --filter realCacheRecovery`.
On this Mac the Debug engine selected and removed all 256 Go shards and npm’s content cache in a
temporary fixture home. The log and receipt each recorded 257 deletions. The fuzz and npx sentinels
survived. Go rebuilt and ran the program, Node loaded the installed dependency and npm verified its
repopulated cache. Process guards used simulated idle inputs. Live runs on the
installed app are in [ACCEPTANCE.md](ACCEPTANCE.md#maintainer-confirmation-december-24-2026).
