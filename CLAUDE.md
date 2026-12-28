# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository. `AGENTS.md` carries the same guidance for Codex, so change both together.

## Project overview

LumenDesk is a native SwiftUI smart-lighting controller for macOS 13+ and iOS 16+ that speaks the LIFX and Govee LAN protocols directly over UDP and Nanoleaf's local HTTP API (plus its UDP external-control stream) — local-first, with no user accounts, vendor SDKs or package managers (no SPM/CocoaPods). The exceptions are both recent and both for the dormant iLightShow client (see Architecture): Google's Brotli decoder, vendored as C source under `Vendor/brotli` (MIT), and that client's own calls to `api.ilightshow.app`, the only code that talks to anything past the LAN. One multiplatform `LumenDesk` app target builds for both platforms from the same scheme, alongside a `Brotli` static library, the macOS-only `LumenDeskTests` bundle and the iOS-only `LumenDeskUITests` bundle, which has a scheme of its own.

## Build and test commands

Building and testing require macOS with Xcode 16+ (the generated project is object version 77). In a Linux session there is no way to compile Swift here; CI (`.github/workflows/build.yml`) is the verification path — keep changes consistent with what it checks.

```sh
# Run unit tests (LumenDeskTests is a macOS-only test bundle)
xcodebuild -project LumenDesk.xcodeproj -scheme LumenDesk -configuration Debug \
  -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test

# Run a single test class or test method
#   append: -only-testing:LumenDeskTests/ScheduleEngineTests
#   or:     -only-testing:LumenDeskTests/DomainTests/testSceneSerialization

# Touch smoke tests, on an iPhone or iPad simulator
xcodebuild -project LumenDesk.xcodeproj -scheme LumenDeskUITests \
  -destination "platform=iOS Simulator,name=iPhone 16" test

# Verify the iOS side still compiles
xcodebuild -project LumenDesk.xcodeproj -scheme LumenDesk -configuration Debug \
  -destination "generic/platform=iOS" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

CI (`build.yml`, one macOS job) runs, in order:

- `git diff --check` on the pushed range — trailing whitespace or whitespace errors fail the build.
- `python3 scripts/audit_lighting_themes.py`, which parses `LightingCatalog.swift` and fails on duplicate/near-duplicate palettes, a dropped original identifier, an unbalanced mood family, a wash theme that doesn't lead with its brightest colour, or a README mood count that has drifted. It then regenerates `THEME_CATALOG.md` and fails if the committed copy is stale.
- `plutil -lint LumenDesk/Info.plist LumenDesk/LumenDesk.entitlements`, and `xcrun actool` validation of both asset catalogs.
- The macOS test suite with `LUMENDESK_RENDER_QA=1`, which turns on the opt-in production view captures in `RoomPlanningTests` (they `XCTSkip` without it). Before it, `scripts/configure_visual_review.py` writes that flag, the render directory and a Music Mode trace path into the test action of the shared `LumenDesk.xcscheme`. Running it locally edits that scheme, so don't commit the result. CI uploads the trace the run writes and fails if it is missing.
- `scripts/check_music_controls_baseline.sh`, which **expects failure**: it copies `testMasterZeroAndLiveCeilingIncludeFlashes` and `testEveryRolePreservesSingleColorThemeAndZeroHoldsPalette` out of the current `MusicModeTests.swift` — by name, and by their position just before `testPaletteDoesNotJumpWhenTempoIsReacquired` — into a checkout of audited revision 3ceeec2, and passes only if both fail there. Its log therefore shows `TEST FAILED` with hundreds of failures on a green run. Renaming, reordering or deleting those three tests breaks this step.
- `scripts/print_visual_review.py`, which checks the rendered captures.
- `xcodebuild analyze` for macOS, then a generic iOS device build.
- A parallel `iOS UI smoke tests` job runs the `LumenDeskUITests` scheme on three simulators: everything on the narrowest iPhone, `ScreenCaptureTests` again on the widest, and `TabletTests` (the split view, skipped on an iPhone) on the smallest iPad. The tests set `LUMENDESK_UI_FIXTURE` (a storage ID, kept across a relaunch) and `LUMENDESK_UI_SCENARIO` (`fresh` or `bedroom`); `UITestFixture` (`#if DEBUG`) then builds a `LightManager` over simulated lights that answer, its own store and defaults, and no Bonjour or Keychain. Tap through `TouchTestCase.tap`, which knows which bars are pinned: XCTest calls a row hittable while a bar covers it. `ScreenCaptureTests` keeps a picture of each main screen at two text sizes, which the job uploads as `ios-screens` whether it passed or not.
- A parallel `Package iOS IPA` job runs `scripts/package_ios.sh` (Release, `generic/platform=iOS`, unsigned) and uploads `LumenDesk.ipa` as a workflow artifact.

On Linux, where there is no Xcode, these checks still run locally:

```sh
# Whitespace errors (CI checks the pushed range)
git diff --check

# Theme catalog audit, then confirm the committed THEME_CATALOG.md is current
python3 scripts/audit_lighting_themes.py
python3 scripts/audit_lighting_themes.py --write
git diff --exit-code -- THEME_CATALOG.md

# Brand assets (needs Pillow; checked with Pillow 12.3). The output is
# byte-identical to what is committed, so the status below must print nothing.
python3 scripts/generate_brand_assets.py
git status --porcelain -- LumenDesk/Assets.xcassets/AppIcon.appiconset BrandAssets

# Stand-in for plutil -lint
python3 -c 'import plistlib, sys; [plistlib.load(open(p, "rb")) for p in sys.argv[1:]]' \
  LumenDesk/Info.plist LumenDesk/LumenDesk.entitlements

# Swift syntax only, where a Swift toolchain is installed
git ls-files -z '*.swift' | xargs -0 swiftc -parse

# Regenerate project.pbxproj after adding, renaming or deleting a file.
# XcodeGen 2.49.0 builds from source with the Linux Swift toolchain (a few
# minutes) and reproduces the committed project byte for byte. It needs
# $USER set, and it also rewrites Info.plist and the shared scheme: keep
# neither change.
git clone --depth 1 --branch 2.49.0 https://github.com/yonaskolb/XcodeGen.git "${TMPDIR:-/tmp}/xcodegen"
(cd "${TMPDIR:-/tmp}/xcodegen" && swift build -c release --product xcodegen)
USER=${USER:-root} "${TMPDIR:-/tmp}/xcodegen/.build/release/xcodegen" generate --spec project.yml
git checkout -- LumenDesk/Info.plist LumenDesk.xcodeproj/xcshareddata/xcschemes/LumenDesk.xcscheme
```

`swiftc -parse` catches syntax errors and nothing more. Full type-checking is not possible on Linux because the code imports SwiftUI and AppKit, so type errors, the XCTest suite, `xcrun actool` and the iOS build only surface in CI.

Other tooling:

- **Release packaging**: `scripts/package_macos.sh` archives Release, signs, notarizes, and writes `dist/LumenDesk-<version>.dmg` using only Xcode/macOS tooling (macOS required). It picks a mode from whatever credentials are in the environment: ad-hoc (arm64 will not run a wholly unsigned binary), self-signed (any non-Developer-ID identity, signed during the archive so `exportArchive` and notarization are skipped, which keeps the Screen Recording and Local Network TCC grants stable across rebuilds), Developer ID, or notarized, and `.github/workflows/release.yml` runs it on `v*` tags. The same workflow also runs `scripts/package_ios.sh`, which builds an unsigned Release iOS app and writes `dist/LumenDesk.ipa` (`Payload/LumenDesk.app`) for AltStore and SideStore, then attaches that IPA to the GitHub Release. Both scripts stamp `MARKETING_VERSION` from the tag (or `--version`) and `CURRENT_PROJECT_VERSION` from the commit count. The release body is the `## <version>` section of `CHANGELOG.md` followed by generated install steps, and a tag with no matching section fails the workflow before it builds. `Info.plist` takes its version from `$(MARKETING_VERSION)`/`$(CURRENT_PROJECT_VERSION)`, which are declared in `project.yml` — **drop them from `project.yml` and a regenerated project ships an empty version string**. `DISTRIBUTION.md` documents credentials and CI secrets.
- **Brand assets**: `python scripts/generate_brand_assets.py` (needs Pillow) regenerates the app icons **and** the SVGs in `BrandAssets/Logo/`, all from the script's `MASTER`/`MICRO`/`COLORS` constants — so a logo redesign means editing those constants, and hand-editing an SVG is pointless because the next run overwrites it. A separate workflow (triggered by changes to the logo files, the script, or the appiconset) reruns the script on PRs and fails if the committed outputs under `LumenDesk/Assets.xcassets/AppIcon.appiconset`, `BrandAssets/AppIcons`, `BrandAssets/Repository`, or `BrandAssets/Logo` don't match what it generates. The mark is the Plan drawing: an exterior envelope, one dominant room against two smaller ones, and a warm and a cool pool of light on the floors of the two that are lit. `MICRO` carries hand-tuned line weights for 16–64 px, where the master's proportional weights fall under a pixel; 16 and 24 px drop the second partition entirely.

There is no browser client, Node bridge, design prototype or GitHub Pages site: commit 140ee57 deleted `web/`, `design-prototype/` and `.github/workflows/deploy-pages.yml`, so the Swift encoders have no JavaScript ports to keep in lockstep. Mentions of them in `NANOLEAF_SHAPES_PARITY.md` and `docs/direction-a-implementation.md` are historical records.

## Adding, renaming, or deleting files

`project.yml` is the project definition. Since 344e7f3 (#177), `LumenDesk.xcodeproj/project.pbxproj` is XcodeGen output: hashed 24-character IDs, object version 77, and one group per folder. The hand-numbered `A1…`–`A4…` IDs that older commits, PRs and CLAUDE.md revisions describe are gone, so don't hand-number entries. A new file compiles only once it is in the committed `project.pbxproj`, because CI builds that file and never runs XcodeGen.

`project.yml` globs whole folders, so a file's folder decides its target:

| Target | Sources | Notes |
|---|---|---|
| `LumenDesk` (app, macOS + iOS) | everything under `LumenDesk/`, except `Resources/Fonts`, which is copied in as a folder resource | Bridging header `LumenDesk/BrotliBridge.h`; links `-lsqlite3`; depends on `Brotli` |
| `Brotli` (static library) | `Vendor/brotli/c/common`, `dec` and `enc`, minus the two dictionary blobs and `static_init_lazy.cc` | C11. Production uses only the decoder; the encoder is reached from `#if DEBUG` code |
| `LumenDeskUITests` (iOS UI-test bundle) | everything under `LumenDeskUITests/` | Its own scheme, so the `LumenDesk` scheme still tests on macOS alone |
| `LumenDeskTests` (macOS unit-test bundle) | everything under `LumenDeskTests/` | Its own `BrotliBridge.h`; built for the scheme's test action only, so Run, Analyze and Archive don't build it |

After adding, renaming or deleting a file, regenerate: `xcodegen generate` on macOS, or the Linux recipe under Build and test commands. Because the IDs are hashed from the project's structure, regenerating changes only the entries for the files that changed; any other change in the diff means a different XcodeGen version or a `project.yml` edit. Hand-editing is still possible (a `PBXFileReference`, a `PBXBuildFile`, a group child and a Sources-phase entry, with fresh 24-character hex IDs), but the next regeneration replaces those IDs.

Build settings live in `project.yml` only: anything set only in `project.pbxproj` is lost at the next regeneration. The comments in `project.yml` record the settings XcodeGen drops or gets wrong by default (`TEST_HOST`, `CODE_SIGN_IDENTITY`, `DEAD_CODE_STRIPPING`, the macOS runpath); keep them.

## Architecture

### LightManager and extracted services

`Services/LightManager.swift` (~2,200 lines, `@MainActor ObservableObject`, plus seven extensions: `LightManager+Transports`, `+Nanoleaf`, `+Studios`, `+RoomsAndScenes`, `+MusicAndState`, `+LookDrafts`, `+LiveShows`) is the single app-state hub, created once in `LumenDeskApp` and injected via `environmentObject`. All UI-facing state publishes through it, but domain logic is deliberately extracted into focused services that LightManager composes, taking injectable clocks/sleep functions so tests are deterministic. Most are UI-framework-free (`CommandCoordinator`, `ConfirmationCoordinator`, `ScheduleEngine`, `PersistenceStore` import no SwiftUI); the exceptions are `AudioReactiveSessionController`, itself an `ObservableObject` with `@Published` state that views observe directly, and `DemoWorkspaceController`, whose snapshots store SwiftUI `Color` values:

- `CommandCoordinator` — vendor-neutral command lifecycle (`unobserved`, then `queued → sending → applied → confirmed / sent / failed / timedOut / cancelled`), pending-device tracking, expected-vs-confirmed device state, debounce/timeout timing via an injectable `Timing`/`sleep`. Vendor clients only encode packets and transport them. Only a **state reading that matches the current request, arriving after it was sent,** confirms it: discovery replies carry no state, a reply that beats the command out of the door proves nothing, and a light that answers again after a failure stays failed until it shows what was asked (`failedExpectations`). Layouts a light cannot report settle as `sent`. `checkConnection` asks for a reading and sends no change; `retryFailedChanges` re-sends, to the lights that failed and no others, repeating the values of the first send (`FirstSend`) because the light may have reported its old state since. A Luna's layout is confirmed only against what was asked for (`requestedMatrixLayouts`), never against the previous reading.
- `ConfirmationCoordinator` — confirmation policy and the pending-request lifecycle; surfaced through the `managedActionConfirmations` modifier, applied in `RootView`, the macOS Settings scene, `MenuBarPopoverView` and **every sheet that can ask for one**: an alert attached to a view behind a sheet never appears, so the coordinator keeps a stack of presenters per window and only the front one presents.
- `ScheduleEngine` — pure schedule evaluation returning `Decision` values (run/skipped/missed) for LightManager to apply; it never mutates devices or sends commands. Injectable `now` and `Calendar`. **Dormant in Direction A**: `LightManager.startScheduleTimer()` has no caller, no view edits schedules, and `PersistenceStore` strips room schedules, solar times and automation overrides on every load and save (see Persistence). Reviving schedules means changing all three together, not just calling the timer.
- `DemoWorkspaceController` — owns the isolated demo workspace and the saved live workspace while Demo Mode (the **Sample Room** in the UI) is active, so demo devices never share mutable state with live ones.
- `PersistenceStore` (`ApplicationPersistence` protocol) — structured state persistence, injectable as a test spy.
- `AudioReactiveSessionController` (exposed as `manager.musicModeController`) — Music Mode session ownership (see below).
- `DebugLog` (exposed as `manager.debugLog`, Foundation-only, injectable) — the in-memory session log behind Settings › Debug log. Thread-safe, so `GoveeClient` and `NanoleafClient`, which LightManager hands its own log (both default to `DebugLog.shared`), write to it from their socket queues; LightManager writes through `trace(_:_:_:)`, which marks Sample Room lines. Client lines carry no Sample Room mark because they describe real network traffic. Only `DebugLog.shared` reads the saved "Record detailed traffic" switch (from standard defaults, as the Settings toggle writes it); nothing else sets a log's verbosity. Anything that can fail on every attempt (saves, a controller's readings) logs the first failure, counts or suppresses repeats, and logs again on a new cause or on recovery, so one stuck fault can't flush the 2,000-line log. `logActivity`, `publishError` and `appendDiscoveryChange` already mirror into it, so new events logged there need no extra call. `.debug` lines are kept only while "Record detailed traffic" is on and their message is not built otherwise. The Settings page observes the log directly, not LightManager, so a burst of lines does not re-render the app.

A reading that differs from the last confirmed one with no LumenDesk command in flight becomes an `ExternalChange` (`Models/ExternalChange.swift`, Foundation-only) in `manager.externalChanges`: what the light reported before and after, when, and the evidence about the cause. Rules easy to break: the LAN protocols carry no sender, so nothing may name an app the light did not report; `before` and the restore point are fixed by the **first** differing reading, so `overrideExternalChange` ("Put it back") always returns to what LumenDesk last held; every transport handler takes `snapshot(device)` **before** folding a reading into the model and passes it to `markSeen(prior:)`; a send no reading confirms (segment and matrix layouts, timed-out commands) goes through `noteUnconfirmedSend`/`recordUnconfirmedSend` with the channels it can move, or the next poll reports LumenDesk's own command as changed elsewhere (a difference on any other channel is still reported); a `markSeen` call without `prior` (discovery, Luna zone replies) carries no state, so it must not raise or settle a change, advance `confirmedAt`, or use up the "had stopped answering" evidence; and an open change is reconciled against its `before` on every state reading, not only when consecutive readings differ.

Effects are managed inside LightManager as `EffectRun`s: one animated effect per scope, several allowed concurrently as long as device sets don't overlap, each holding a snapshot for restore-on-stop.

LightManager reaches LIFX and Govee only through `LIFXCommanding`/`GoveeCommanding` (`Services/LightTransports.swift`), opened by an injectable `LightTransportFactory` in `start`. Tests substitute recording transports there (`LightRig` in the test target) and assert exact recipients.

Who a control acts on is a `RoomTarget`: `.wholeRoom` or `.lights(ids)`, where an empty set is an explicit none. Nothing may turn one into the other. A saved light that discovery has not found is a `MissingFixture` drawn from `knownFixtures`, never dropped from its room or counted as confirmed.

**Previews** (`LightManager+LookDrafts`): one runs at a time and belongs to a `LookPreviewOwner`. Only its owner may end it, through `endPreview(ownedBy:)`. Any other change to a light calls `supersedePreview`, after which the preview has no claim on that light. A preview with no light to show it on does not start.

**Saving**: anything reported as saved goes through `commitDurably`, which writes first and publishes only once storage has it. `persistApplicationState()` is best-effort, for state nobody is told was saved. The composer's draft is a `LookComposition` and setup's is a `RoomSetupDraft`: plain values that touch no light and no saved state until they are committed.

### Vendor transport

`Services/UDPSocket.swift` wraps BSD sockets (broadcast, multicast, unicast). On top of it:

- `Services/LIFX/` — `LIFXProtocol` builds/parses binary LAN packets; `LIFXClient` discovers via UDP broadcast on 56700 (`GetService`) and sends power/HSBK/matrix commands. LIFX Luna matrix support (product IDs 219/220) lives in `Models/LIFXMatrix.swift`.
- `Services/Govee/` — `GoveeProtocol` builds LAN JSON messages; `GoveeClient` discovers via multicast `239.255.255.250:4001`, binds UDP 4002 for replies, commands on 4003. Two community-documented extensions handle RGBIC segments: `razer` (volatile real-time streaming, used for live preview and Music Mode frames) and `ptReal` (relays Govee Home's 20-byte BLE-format commands for durable segment layouts). `GoveeClient` paces commands ≥0.1 s apart per device and coalesces same-kind payloads to the newest, because Govee firmware drops back-to-back datagrams.

- `Services/Nanoleaf/` — Shapes over the documented local HTTP API (port 16021, Keychain pairing). `NanoleafClient` runs one ordered, coalescing lane per controller, the `GET /events` stream, and the external-control v2 UDP stream (port 60222, paced to 10 Hz, owner-scoped). `NanoleafLayout`/`NanoleafTopologyParser` parse layouts strictly by controller + panel ID; `NanoleafGeometry` draws from shape type (never the deprecated `sideLength`) and holds the one clockwise wall transform used for drawing, hit testing, numbering, themes, effects and Music Mode. `NanoleafShapesController` owns walls, output claims (design, preview, stream), editing sessions and the Demo Mode simulated wall. Rules easy to break: orientation and designs count only once a reading taken **after** the write confirms them (`awaitingWrite`); master brightness is a multiplier, so static designs carry each panel's level in RGB and streams hold master brightness at full and restore it; LumenDesk never deletes controller scenes and asks before replacing one; test vectors come from Nanoleaf's documentation or Hyperion, never from the encoder under test. The original Aurora (Light Panels, `NL22`) rides the same code as a second `NanoleafProductFamily`: `shapeType` 0 is a paintable 150-unit triangle under the same vertex convention, there is no controller entry or touch, and live output is external control **v1** (one-byte IDs, port taken from the activation reply, frames still sent to the paired address) instead of v2 on 60222. The Essentials Wi-Fi bulb (`NL75`, matched by model prefix) is the third family: a single emitter with no panels, geometry, touch or stream, driven entirely through `state`, with `streamProtocol` `nil` so it can never open a panel stream. It opens its own colour page (`LightPageModel.nanoleafEssentials`), not the wall editor.

LIFX and Govee clients report discovery and state through delegate protocols back to LightManager; `NanoleafClient` reports through closures (`onUpdate`, `onEvent`, `onStreamStatus` and others) that LightManager sets. The device model (`Models/LightDevice.swift`) is brand-agnostic; device IDs are vendor-prefixed strings (`lifx:…`, `govee:…`, `nanoleaf:…`).

Nothing opens a socket or searches until `findLights()`, or `resumeWorkspace()` for someone who has asked before or has rooms (`canSearchUnasked`), because the first search raises the Local Network prompt. What a search may claim is `DiscoveryOutcome`; silence is `nothingAnswered`, and `permissionDenied` needs the system's own policy error.

Discovery never relies on a single broadcast. `LocalSubnet` (in `UDPSocket.swift`) enumerates every usable IPv4 interface from `getifaddrs` — netmask included, tunnels and Apple's peer-to-peer radios excluded — and `UDPSocket.probeSubnets` aims one pass at each interface's subnet-directed broadcast, the limited broadcast, and every host on those subnets, on **both** platforms. Limited broadcast and unpinned multicast follow the default route, which on a machine holding a VPN route is the wrong interface; Govee multicast is therefore sent and joined per interface via `IP_MULTICAST_IF`/`ip_mreq`. The broadcast targets are sent over several spaced rounds because Wi-Fi carries broadcast unacknowledged at the lowest basic rate and a bulb in power save drops it; the unicast sweep is paced in bursts (a tight 253-packet burst returns `ENOBUFS` while ARP resolves) and runs twice with an ARP-warming gap. `LightManager.scanWindow` must stay longer than all of that combined. Each pass returns a `DiscoveryProbeReport`, which is what lets the diagnostics card separate "nothing answered" from "nothing left the machine" — don't reintroduce a `try?` on a discovery send. The report counts `datagramsSent`, `addressesUnoccupied` and `datagramsFailed` **separately**: `EHOSTUNREACH`/`EHOSTDOWN` on a directly-connected subnet is ARP giving up, so it means "no device at that address" and is most of any sweep — folding it into failures made a healthy scan accuse the user's VPN. `ENETUNREACH` stays a failure on purpose.

Address a Govee device by the source address of its reply (`GoveeClient.commandAddress`), never the `ip` field in the scan payload: that field is baked at join time and goes stale across a DHCP renewal, which sent every command to a dead address. `LIFXClient` has always used the source address.

The LIFX and Govee clients must notify their delegate on **every** discovery response, not only when the address changed. LightManager folds a repeat into the existing device; suppressing repeats meant a rescan never counted the light or re-marked it seen, and a single dropped callback (Demo Mode swallows live callbacks) hid the light until its address changed or the app restarted.

### Themes

`Models/LightingCatalog.swift` holds 48 static themes. Each is a palette plus a `ThemeDistribution` (`wash`, `anchored`, `gradient`, `alternating`, `scattered`) saying where those colours are meant to land. Identifiers are load-bearing — favourites, intent cards, and saved Music Mode palettes resolve by them — so never rename or repurpose one. The list is built with one `add(...)` call per row rather than as an array literal, for the same type-checker reason `GoveeSegmentProfile` is.

A palette entry is chroma plus level, not a colour. `Models/ThemePalette.swift` (`PaletteTone`) decomposes each hex with its own HSV maths, deliberately not through `NSColor`/`UIColor`, so it is identical on both platforms and in tests. `LightingTheme.normalizedTones` measures every level against the palette's brightest entry and floors it at 0.2. **The colour is sent at full value and the level rides the brightness channel** — LIFX takes hue/saturation/brightness as independent channels and ignores how dark the authored hex was, while Govee takes raw RGB and would dim by it twice. Sending the authored hex makes the same theme land differently on each brand; this is also the shape `applyScene` already restores in, so themes captured into scenes round-trip.

`Services/ThemePlanner.swift` is pure and Foundation-only: a theme plus ordered `ThemeFixture`s (`.solid`, `.segments`, `.matrix`) becomes one `ThemeFixturePlan` per light, carrying tone, brightness, kelvin, an optional `GoveeSegmentState`, an optional `LIFXMatrixState`, and a `ThemeAdaptation` recording what the fixture could not show. `LightManager.applyTheme` plans once, then routes each plan through the existing `applySegments` / `applyLIFXMatrix` / `sendColor` paths with `recordUndo: false, announce: false`, so undo is recorded once for the batch and one toast names any adaptation. Rules that are easy to break:

- A lone `.solid` fixture takes the key colour at the theme's **full** brightness; otherwise a dark-keyed theme would light a one-bulb room at a fraction of what the slider says.
- A `.wash` theme's first colour must be its brightest (within 15%), because that colour fills the whole room. Both the audit script and `LightingThemeTests` enforce it.
- Gradient ramps are quantised to `ThemePlanner.maximumGradientStops` (16), so a 200-bead string doesn't become 200 `ptReal` packets.
- Low-saturation entries carry a white point, since LIFX renders them from kelvin rather than hue. Saturated entries leave the device's kelvin alone.
- A fixture with a `simultaneousZoneLimit` keeps the zones the user already had lit (`preferredZones`), so a theme never moves the light around an H60B0.

Every catalog theme is also a Music Mode palette (`LightingTheme.musicPalette`, `MusicModeConfiguration.selectPalette(_:)`). Identity is recovered by comparing colour lists, not by storing a name, so the persisted schema is untouched and a hand-edited palette reports as custom. **Selecting a palette changes the colours and nothing else** — never `allowsFlashes`, `flashIntensity`, `maximumFlashFrequency`, or `photosensitivitySafeMode`.

### Persistence

`PersistedApplicationState` (in `Services/PersistenceStore.swift`) is the versioned structured state — currently `schemaVersion` 3. `PersistenceStore.live()` stores it in SQLite at `Application Support/LumenDesk/RoomCanvas.sqlite3` through `SQLiteStateDatabase` (`Services/SQLiteStateDatabase.swift`, store `user_version` 1, `journal_mode = DELETE`): rooms and Looks are ordered rows in `rooms` and `looks`, everything else is a JSON payload in `metadata`, and each successful save refreshes `RoomCanvas.sqlite3.backup`. `load()` walks a recovery path: the database; then its backup, moving an unreadable primary aside as `.corrupt-<time>` or `.unreadable-<uuid>`; then a JSON file found at the database URL (tests, development and 1.x builds put one there); then the 1.x `ApplicationState.json`; then the per-key `UserDefaults` values the earliest releases used. A migrated JSON file is kept as `RoomCanvas.sqlite3.legacy.json`. A state with a newer schema than this build understands loads as empty rather than being rewritten.

Every load **and** save passes through `migratedAndNormalized`, which, because Direction A makes no unattended guarantee, empties room `schedules`, resets `solarPreferences`, and clears `automationOverrides` and `activityEvents`. Those fields still decode, so they survive only in the preserved legacy JSON; nothing written to them reaches disk. In particular `logActivity` history is session-only.

Lightweight view preferences stay in `UserDefaults`/`@AppStorage` at their call sites, keyed through `AppPreferenceKey` (`Models/UXEnhancements.swift`) or literals like `LumenDesk.hasOnboarded.v1`. Decoding is tolerant by convention: every field decodes with `(try? container.decode(...)) ?? default` so older archives and exports never fail, and Nanoleaf collections decode entry by entry through `LossyDictionary`/`LossyArray` (`Services/LossyCodable.swift`) so one damaged design doesn't drop the rest. Unapplied painter drafts (`goveeSegmentDrafts`, `lifxMatrixDrafts`), `knownFixtures` and `recentlyDeleted` are local only; `roomMusicPresets` is also exported. When adding persisted state, add the property, its `CodingKey`, and a tolerant decode line; bump `currentSchemaVersion` when semantics change, and put any rewrite of older state in `migratedAndNormalized`.

Backup and restore (macOS app menu, and Settings › Backup on both platforms) does **not** reuse `PersistedApplicationState`: it goes through the separate `ConfigurationArchive` struct in the same file, whose fields are mapped by hand in `exportConfiguration(from:)` and `importingConfiguration(from:into:)`. A property added only to `PersistedApplicationState` persists locally but silently drops out of exported configurations — exportable values must also be added to `ConfigurationArchive` (as optionals, so configurations exported by older versions still import) and to both mappings.

### Music Mode

Flow: `AudioCaptureService` (ScreenCaptureKit system audio on macOS, AVAudioEngine microphone on iOS) → `MusicFeatureAnalyzer` (FFT features) → `AudioReactiveSessionController` (one render clock, non-overlapping scope sessions) → `MusicChoreographyEngine` (features + `MusicModeConfiguration` + `FixtureTopology` → vendor-neutral `MusicLightingFrame`) → `MusicLightingRenderer` (latest-frame-per-fixture coalescing, independent per-transport rate ceilings) → LightManager (existing scope/conflict/undo/restore rules). Invariants:

- The catalog identifier remains `music-pulse` for saved-state compatibility.
- A response belongs to a room (`musicPreset(for:)`/`setMusicPreset(_:for:)`); timing, playback following and flash safety stay app-wide and a preset can never loosen them. Rooms share one source.
- A running show remembers its source as a `LiveShow`. The Sample Room and iOS backgrounding stop it properly and bring back that source or nothing; no path may fall back to the microphone. Behind the screen on iOS every show stops, restores, and waits to be resumed by choice.
- Live frames never emit persistent `ptReal` writes — RGBIC devices get the volatile razer stream only.
- Photosensitivity-safe mode is on by default; `FlashSafetyLimiter` enforces a non-configurable hard ceiling of 3 flashes/second that no code path may bypass. Reduced Motion also disables flashes.
- `BeatTracker.beatsPerBar` stays 4. Metre detection is an overlay (`MetreTracker` in the same file) so existing downbeat tests keep passing.

### iLightShow analysis client (dormant)

`Services/Ils/` (#177) fetches a track's beat analysis from iLightShow's server by ISRC. **Nothing calls it yet**: no view, LightManager path or Music Mode code references any `Ils` type. README's "no account, cloud authority" line holds only while that stays true, so wiring it in means updating README and the overview above in the same change.

- `IlsClient` (an `actor`) runs `POST /ils/app-auth/challenge`, then `POST /ils/app-auth/enroll/{platform}`, then a DPoP-authenticated `GET /ils/v3/isrc/{isrc}` against `api.ilightshow.app`. It allows 20 s per request and 40 s per resource, caps a response at 8 MiB, validates the ISRC before it becomes a path component, and retries once after a 401.
- `IlsDPoP.swift` holds the P-256 signing key and `IlsKeychain`, a `ThisDeviceOnly` Keychain store. `IlsClient` keeps the access token there too, bound to the key's RFC 7638 thumbprint, so a token outliving its key is thrown away.
- `IlsCrypto` → `IlsBrotli` → `IlsAnalysis`: AES-256-GCM open, Brotli decode (16 MiB ceiling), then a protobuf decode into 100 Hz frames. `IlsAnalysis.beatMap` maps the result onto Music Mode's `BeatMap` (`Services/BeatMap.swift`). The encoders (`IlsCrypto.seal`, `IlsBrotli.compress`) are `#if DEBUG`, for building test fixtures.
- Its own comments say the wire format, the decryption key and the auth flow were read from the iLightShow 4.0.0-beta Android APK, and that macOS enrollment depends on a matching server-side change. `IlsBundleTests` builds synthetic bundles; no test or CI step contacts the real server.

### Views and navigation

`RootView` (in `LumenDeskApp.swift`) always shows `RoomCanvasShellView`; on a
first run (`LumenDesk.hasOnboarded.v1` unset) the shell opens Add lights
immediately instead of a separate onboarding screen. `Views/RoomCanvasView.swift`
holds the shell. Where the horizontal size class is compact (iPhone, narrow iPad
windows) it is a `NavigationStack` driven by `RoomCanvasSessionStore.compactPath`
through `CompactRoomStack`, which holds the path in its own `@State` (bound straight
to the session, SwiftUI dropped pushes);
elsewhere, a `NavigationSplitView`. A collapsed split view only moves on through
a selection it owns, which is why the two are separate. Both read the same
`selectedRoomID` and `editorDeviceID`, and every way into a room goes through
`session.select`. The detail is a light page (`Views/LightPages/LightPageView.swift`,
chosen per model by `LightPageModel`), the selected room's workspace
(`RoomCanvasWorkspace`, the Room Stage built on `DirectionARoomField`), or
`RoomCanvasEmptyState`. `Views/RoomCanvas/` holds the session store, status and the
pinned controls. The session remembers only where the person is looking, who the
controls target and which sheet or tool is open; fixture state stays in
`LightManager`. Feature screens are sheets from the shell: `LookComposerView`,
`AddOrRepairRoomView` (Add lights, in `AddLightsView.swift`), `RoomLiveView` (Live /
Music Mode), `RoomStatusView`, `RoomCanvasSettingsView` (a list on iOS, tabs on
macOS) and `LooksLibraryView` (in `PolarScreens.swift`). Segment Studio
(`GoveeSegmentEditorView`), the Luna editor and the Nanoleaf Shapes studio open from
light pages and share `LightDraftBar`: Apply is the only thing that sends, and
leaving keeps a draft. macOS adds the Settings scene (⌘,, the
same `RoomCanvasSettingsView` with toolbar tabs), a `MenuBarExtra`
(`MenuBarPopoverView`), and menu commands that reach the window through
`LumenCommandBus` notifications (`LumenCommands.swift`). Region editors use
explicit selection (`SpectrumRegionSelection`): None edits nothing; room bulk
controls keep their own whole-room default.

The visual system is **Polar Instrument**: a dark stage (`#070B14`) and desk,
an ice-chalk foreground, blue `accent` actions, mint for confirmed state, and
actual device colour. `Design/PolarTokens.swift` is the source of truth for
colours, spacing, radii and the `polarDisplay`/`polarUI`/`polarMono` fonts (all
system faces); `Design/PolarComponents.swift` has `polarPanel`,
`PolarButtonStyle` and the shared pieces. `Lumen`, `LumenType` and `LumenToken`
in `Theme.swift` are older names that now alias Polar values; new code should
use `Polar` directly. `DesignControls.swift` holds faders and validated
exact-value rows (`SpectrumValueRow`, a name left over from the previous
"Spectrum Studio" system). Use native menus, fields, sheets and colour pickers.

Touch rules: controls need `PolarTouch.minimum` (44 on iOS, 0 on macOS) of touchable
space; white text goes on `Polar.accentFill`, never `Polar.accent` (3.2:1); the
`polar*` fonts map to text styles on iOS so they scale, so don't add fixed
`.system(size:)` text or fixed row heights; faders and dials use the system slider on
iOS (`PolarTouchSlider`), because a drag with no minimum distance fights the page's
scroll; tool rows use `PolarToolRow`, which wraps; tooltips naming keys or clicks use
`desktopHelp`, since iOS reads `help` aloud. A bar that stays on screen takes `polarPinnedBar()`, which stops its text
growing at the accessibility sizes so it can't cover the page. Keep one vertical
scroll per page.


## Conventions and invariants

- **Scope guard for UI work**: visual refactors must not change LAN protocols, discovery, scheduling semantics, scene persistence, held-segment-layout behavior, or command transport. Keep behavioral changes separately testable from presentation changes.
- **Volatile vs. durable segment state**: live preview (razer) is intentionally volatile — closing Segment Studio without applying is a true cancel. Only Apply writes durable state. Devices whose firmware has no static segment write (string, curtain and permanent outdoor lights: every `GoveeSegmentProfile` with `appliesViaStream`; the H60B0 Uplighter is not one, since its zones go out as section commands) get their layouts *held* through the razer stream by LumenDesk and re-applied every 30 s, on reconnect, and on power-on — don't "fix" that re-apply loop away. The hold covers only layouts LumenDesk put on the light during the current run (`streamHoldIDs`): opening the app must leave every light as it finds it, so a layout an earlier run held is marked not on display at first discovery (`releaseStreamHoldFromEarlierRun`) and is never re-sent until the user applies it again.
- **Tests** (XCTest, `@testable import LumenDesk`): mirror the existing style — inject `now`/`sleep`/`calendar` instead of sleeping, generate PCM buffers or deterministic feature snapshots for audio paths, and test protocol encoders byte-for-byte (`ProtocolTests`). Coordinator-level behavior (command lifecycle, confirmation, schedules, persistence migration, demo isolation) is where coverage lives; `LumenDeskUITests` covers only the everyday touch path, over `UITestFixture`. Opt-in AppKit-hosted production view captures live in RoomPlanningTests.
- Debug builds set `REGISTER_WITH_LAUNCH_SERVICES=NO` on macOS so temporary DerivedData builds don't become candidates for the Screen Recording permission relaunch; Music Mode re-registers the running bundle before requesting access. Keep this when touching `project.yml`.
- `README.md` is the detailed user-facing feature reference — update it when behavior, shortcuts, or supported devices change.
