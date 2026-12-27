# LumenDesk

LumenDesk is a native SwiftUI room-lighting instrument for macOS, iPhone, and
iPad. Direction A, **Room Canvas**, makes the physical room the primary
interface: select and place fixtures directly, shape one composition across
unequal hardware, see what each light confirmed, and restore the room when an
experiment ends.

There is no account, cloud authority, browser client, local web server, or
listening service. LumenDesk talks directly to supported fixtures while the app
is active.

## Room Canvas

- A room-only navigator replaces feature-level destinations.
- The live canvas shows literal fixture colour, output level, reachability, and
  relative placement.
- Selection exposes shared power, brightness, white point, and colour controls.
  Click a light to add or remove it. The bar above the canvas shows how many
  lights are selected and offers **All**, **None**, and **Invert**. On macOS,
  drag a box across empty floor to select every light it touches; hold Shift
  or Command to add to the current selection instead. **Lights in room**, beside
  the canvas, lists every light by name with a checkbox.
- Segment, matrix, and panel tools appear only for a fixture with that
  capability.
- Status is explicit: **Confirmed**, **Pending**, **Changed elsewhere**, or
  **Needs attention**. Every state uses wording, geometry, and colour.
- **Changed elsewhere** names the light, shows each value it reported before
  and after, and says when the difference was read. Select the light, or click
  the room's status, to see it. **Put it back** re-sends what the light showed
  before the change (Undo returns to the change); **Keep this** accepts the new
  state. LIFX and Govee lights do not report who changed them, so LumenDesk
  names a cause only where the light gives one: a Nanoleaf scene, a tapped
  panel, or a light that had stopped answering.
- **Add or repair room** is one Prepare → Find/identify → Place → Verify flow.

## Looks

A Look is a saved room composition. The canvas includes immediate Evening,
Reading, Movie, and Bright templates, saved Looks, and **Save current**.
The built-in collection includes 48 curated static themes, all rendered through
the same capability-aware planner. **Color themes** in the room or selection
controls and the Look shelf previews a theme on the room without applying it as a
saved Look; the complete collection is grouped by mood.

The Look Composer includes every theme alongside Ember & Moss. **Original**
keeps a theme's authored spread and brightness; Spatial wash, Gradient, and
Exact fixture brushes let you change its distribution.
The pure capability renderer distributes one palette across normal bulbs,
Govee RGBIC segments, LIFX Luna zones, and Nanoleaf panels. It states every
adaptation instead of implying all fixtures can render the same detail.

The onscreen preview shows the planned segment, matrix, or panel colours.
**Preview on lights** starts a live preview; subsequent palette, brush, fixture
assignment, scope, and transition edits update it automatically.
Preview changes real output but remains recoverable: **Restore before preview**
returns the opening snapshot. **Save Look** keeps the preview and stores the
result. Apply and shared controls use the existing per-device command
coordinator, so partial results remain visible beside their fixtures.

Existing saved scenes migrate as Looks without losing device snapshots.

## Live

Live is a foreground room response, not a show-authoring console:

- choose system audio on macOS, microphone on iPhone/iPad, or an audio file;
- choose **Calm**, **Pulse**, or **Spatial**;
- stop and restore the exact opening room state.

Audio analysis is local and is not retained. The simplified surface does not
expose cue stacks, timelines, MIDI mapping, beat-map authoring, schedules, or
unattended automation.

## Supported local hardware

- LIFX LAN bulbs and the LIFX SuperColor Luna matrix
- Govee LAN lights, including recognized RGBIC segment and fixed-zone models
- Nanoleaf Shapes and Aurora, including pairing, controller layouts, per-panel
  designs, and live panel output
- Nanoleaf Essentials Wi-Fi bulbs (NL75 A19/E26), paired over the same local
  API and driven as a single colour/white emitter

Unknown or partially reported hardware falls back to a safe single-colour
capability. Physical output is best-effort: the app distinguishes a sent
command from a state the fixture actually reported.

## Persistence and privacy

Rooms and Looks are ordered first-class rows in
`Application Support/LumenDesk/RoomCanvas.sqlite3`. Supporting capability state
is committed in the same SQLite transaction. The store is schema-versioned and
maintains `RoomCanvas.sqlite3.backup` after every successful save.

On first Direction A launch, the previous `ApplicationState.json` is decoded,
normalized, preserved as `RoomCanvas.sqlite3.legacy.json`, and migrated. Rooms
and scenes become Rooms and Looks. Removed schedule and novelty data remains in
that preserved legacy file but is neither executed nor copied into the active
store.

**Back Up Rooms & Looks** exports portable versioned JSON. Nanoleaf credentials
remain in Keychain and never enter SQLite backups or exported files.

## Debug log

**Settings › Debug log** shows what LumenDesk did and what went wrong this
session: scans and what each vendor's discovery sent, lights found, moved,
stopped answering or back online, commands no reading confirmed, send
failures (including Govee status polls that never raise an alert), Nanoleaf
request and live-stream failures, outside changes, Looks and themes applied,
Sample Room sessions, and every alert the app showed. A save that fails is
logged here too, where before it vanished silently: once, however many edits
it fails on, and again when saving works.

- Filter by level (Everything, Info and up, Warnings and errors, Errors only),
  by area (Discovery, LIFX, Govee, Nanoleaf, Commands, and so on), or by text.
- **Record detailed traffic** adds every discovery reply, queued command and
  background poll failure. It is off by default and remembered.
- **Copy All** and **Export…** produce plain text: a header with the app
  version, OS version and light counts by brand, then one timestamped line per
  entry. Export saves a `.txt` file on macOS and opens the share sheet with
  one on iPhone and iPad. **Clear…** asks first.
- The log lives in memory only, holds the newest 2,000 lines, and is gone when
  LumenDesk quits. Lines written while the Sample Room is open are marked as
  such. Lines name your lights, their IDs (which include LIFX MAC addresses)
  and local network addresses, so read an export before you share it.

## Build

Requirements:

- Xcode 16 or newer
- macOS 13+ target or iOS/iPadOS 16+ target

Open `LumenDesk.xcodeproj`, select the `LumenDesk` scheme, and build. The target
links the system SQLite library and bundles the licensed DejaVu Sans Condensed
and Open Sans font files in `LumenDesk/Resources/Fonts`.

Command-line verification on macOS:

```sh
xcodebuild \
  -project LumenDesk.xcodeproj \
  -scheme LumenDesk \
  -configuration Debug \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  test
```

The CI workflow also builds a generic iOS device target and runs static
analysis. LAN discovery, permissions, VoiceOver, and real fixture rendering
still require device-level verification.

### iPhone and iPad (AltStore / SideStore)

GitHub Actions packages an unsigned `LumenDesk.ipa` (`Payload/LumenDesk.app`)
from the Release iOS build. AltStore and SideStore re-sign that IPA with your
Apple ID and install it on the device.

- **Pull requests and `main`:** open the **Build** workflow run and download
  the **LumenDesk.ipa** artifact. GitHub wraps artifacts in a zip, so unzip
  once and sideload the inner `LumenDesk.ipa`.
- **Tagged releases:** download `LumenDesk.ipa` from the GitHub Release,
  alongside the macOS disk image.
- **Manual run:** **Actions → Build → Run workflow**, or **Actions → Release
  → Run workflow**.

Requires iOS or iPadOS 16 or later. On iOS 16 and later, turn on Developer
Mode after trusting your Apple ID. Free Apple ID installs expire after 7 days
unless AltStore or SideStore refreshes them.

To package locally on a Mac with Xcode:

```sh
./scripts/package_ios.sh
```

That writes `dist/LumenDesk.ipa`.

## Architecture

- `RoomCanvasView.swift` — room session, live canvas, selection inspector,
  Looks, commissioning, and simplified Live UI
- `ThemePlanner.swift` — pure, deterministic capability-aware Look planning
- `LightManager.swift` — foreground command transactions, recovery snapshots,
  observation reconciliation, and vendor orchestration
- `CommandCoordinator.swift` — bounded/coalesced command lifecycle and
  best-effort confirmation
- `SQLiteStateDatabase.swift` — versioned SQLite Rooms/Looks store and backup
- `PersistenceStore.swift` — migration and portable Room/Look archive boundary
- `Services/LIFX`, `Services/Govee`, `Services/Nanoleaf` — native local protocol
  implementations

The source-to-implementation matrix and environment-limited verification log
are in [`docs/direction-a-implementation.md`](docs/direction-a-implementation.md).

## License

LumenDesk source is available under the repository [`LICENSE`](LICENSE).
Bundled font notices are retained beside their binaries in
`LumenDesk/Resources/Fonts`.
