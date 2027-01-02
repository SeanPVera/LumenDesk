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

- A room-only navigator replaces feature-level destinations. On iPhone, and in
  iPad windows too narrow for two columns, tapping a room opens it; Back returns
  to the list. Wider windows keep the rooms and the open room side by side.
  On an upright iPad, or in a smaller iPad window, the room list closes once
  you choose a room.
- The live canvas shows literal fixture color, output level, reachability, and
  relative placement. Saved lights keep their name and place before discovery
  finds them, and the room says how many are responding. Room thumbnails share
  the plan's positions and colors. **Subdued lighting** in General softens
  the screen glow without sending a command.
- **Plan** and **List** share one selection. iPad places the inspector and
  light list below the plan in portrait and beside it in landscape when
  space allows. A narrow window uses the phone layout.
- Choose **Visual guide** in the room menu or above the plan. Only
  the Sample Room starts furnished. Other rooms start with **Outline**.
  Pick **Bedroom**, **Lounge**, or **Studio** to add furniture. Change
  or mirror the guide on this device without moving saved lights.
  **Bedroom** combines six local renders with fixture colors, levels,
  and positions to show relative lighting. It does not measure lux.
- Selection exposes shared power, brightness, white point, and color controls,
  and every control names who it changes. White point offers only what all the
  selected models can show, and says which light sets the limit.
  - **iPhone and iPad** — Tap one light to focus it. Tap it again or use the
    arrow to open its page. **Select** builds a group, **Whole room** returns
    to all lights and **Arrange** moves them. The brightness arc shows each
    light's level. In a compact window, **Color & white** replaces the
    Looks shelf in place while the dimmer stays pinned. Done brings the
    shelf back. Large text puts the list first. While Live runs, Stop and
    restore stays in reach.
  - **macOS** — Click to focus a light, double-click to open its page, and use
    Command-click or the checkboxes to build a group. Drag a box across the
    floor to select lights, holding Shift or Command to extend the selection.
    **All**, **None** and **Invert** are also available. Enter an exact
    percentage or white point and press Return to send it. Leaving the field
    cancels an unfinished edit.
  - **None** means none: nothing changes until you choose a light or the whole
    room again.
- Segment, matrix and panel tools appear only for compatible fixtures.
  The Govee painter distinguishes temporary preview from **Apply to light**.
  Closing the painter keeps the draft and ends its preview. **Discard draft**
  asks first. The room inspector asks before a solid output replaces a
  zone, matrix or panel layout. Immediate controls on Glide and Uplighter
  pages are labeled separately.
- The four quick Looks apply to the named selection. **Preview Looks** tries
  a theme. Compare shows the opening and preview levels and colors for
  each light still in the preview. Keep or restore from the same shelf.
- Status is explicit: **Waiting for a reading**, **Pending**, **Sent, not
  confirmed**, **Confirmed**, **Changed elsewhere**, or **Needs attention**.
  Confirmed is only ever earned by a reading from the light that shows what was
  asked; layouts a light cannot report stay Sent. Open room status to see the breakdown
  and retry a failed change on an individual light. Every state uses wording, a symbol, and color.
- **Check connection** asks a light whether it is there. **Retry failed
  changes** sends a lost change again, only to the lights it failed on. The app
  shows what a light last reported apart from what it was asked for.
- **Changed elsewhere** names the light, shows each value it reported before
  and after, and says when the difference was read. Select the light, or open
  the room's status, to see it. **Put it back** re-sends what the light showed
  before the change (Undo returns to the change); **Keep this** accepts the new
  state. LIFX and Govee lights do not report who changed them, so LumenDesk
  names a cause only where the light gives one: a Nanoleaf scene, a tapped
  panel, or a light that had stopped answering.

## Adding lights

**Add lights** is one flow: find lights, choose their room, then name and check
them. On a first run it asks before it searches, because the search is what
brings up the system's Local Network prompt, and offers the Sample Room instead.

- An empty search says what is known: no network, access refused by the system,
  another app holding Govee's port, search packets blocked, or simply that
  nothing answered, which is not proof of any of the others.
- Everything you choose is a draft until **Open room**. Cancel, closing and
  going back change no room, position or name. If saving fails, the draft stays
  and can be tried again. Pairing a Nanoleaf controller is the exception: it
  stays paired, and the app says so.
- Every edited name is saved on Open room, Return or not. Lights that aren't
  answering are counted, and stay in the room marked Needs attention.

### Pairing Nanoleaf

LIFX and Govee lights need no pairing. A Nanoleaf light does, once, and how it
accepts a new app depends on the product. Set it up in the Nanoleaf app first,
on the same network as LumenDesk. Then choose **Pair…** beside it in Add lights
or under **Settings › Network**, where you can also type its address.

**Shapes and Aurora**

1. Press **Start pairing**, then hold the controller's power button for 5–7
   seconds, until its LED flashes.
2. Keep holding until the countdown finishes.

**Essentials Wi-Fi bulbs** have no button, so the Nanoleaf app lets LumenDesk in:

1. In the Nanoleaf app, open the bulb's **Device Settings**, tap **Connect to
   API**, then **Enable**.
2. Come straight back to LumenDesk and press **Start pairing**. The bulb accepts
   a new app for only 30 seconds.

If **Connect to API** isn't there, look for **Enable API** under **Advanced
Settings** and turn it on, or update the bulb: it needs firmware 3.0.10 or
later. Essentials bulbs that use Thread instead of Wi-Fi have no local API and
can't be paired. Steps follow Nanoleaf's [Matter WiFi Essentials Open API][nl-essentials].

[nl-essentials]: https://nanoleaf.atlassian.net/wiki/spaces/nlapid/pages/2296381472

### Deleting rooms

Deleting a room always asks and names its lights. Deleted rooms and Looks wait
under **Settings › Backup › Recently deleted**; a room comes back with its lights
and their places.

## Looks

Evening, Reading, Movie, and Bright apply immediately to the lights named
above the shelf. **Save current** captures just those lights as a new Look.
A saved Look opens a review from the sidebar, shelf, or library. Apply the
overlap with your selection, or explicitly choose the listed saved lights
in one room. If the sets do not overlap, only the saved group is offered.
A room switch is named before you approve it. An empty selection sends
nothing. A change in recipients while reviewing requires a new review.

**Preview Looks** includes 48 curated static themes grouped by mood. Each
uses the same capability-aware planner. **Keep** leaves the result in
place with Undo available. **Restore** returns the lights the preview
still controls. Neither action overwrites a manual change made since.

The Look Composer has one row per light: whether it is in the Look, on or off,
color, and level.

- Starting a preview outside the original selection names the lights and
  asks first. So does including another light while the preview runs; decline,
  and the preview goes on without it. You can still edit and save a draft
  without starting a preview.
- **This room** or **All rooms** sets which lights can change at all. Lights in
  other rooms change only if you include them. Editing one room's part of a Look
  that covers several leaves the rest of it as saved.
- Power is its own choice. Recoloring a light that is off keeps it off.
- A light whose Look holds a segment, zone or panel layout keeps it until you
  agree to replace it with one color.
- Start from one of the quick palettes, or open **All** for every theme beside
  Ember & Moss. Choosing one recolors the draft and sends nothing while Preview
  is off. **Revert** undoes the palette, name and rows together.
- **Preview on lights** shows the draft on the included lights that are
  answering, and counts how many were reached, confirmed and skipped. With no
  light to show it on, Preview stays off and says why. Closing puts the lights
  back; saving keeps them. A light changed by hand during a preview is left as
  you set it.
- If a Look can't be saved, the composer stays open marked **Unsaved**, with
  **Try again** and **Export a copy**. Nothing saved before is touched.

**Previous versions**, in a Look's menu, lists every version saved over and
restores one.

The pure capability renderer distributes one palette across normal bulbs,
Govee RGBIC segments, LIFX Luna zones, and Nanoleaf panels. It states every
adaptation instead of implying all fixtures can render the same detail.

Existing saved scenes migrate as Looks without losing device snapshots.

## Live

Live is a foreground room response, not a show-authoring console:

- choose system audio on macOS, the microphone on iPhone and iPad, an audio file
  (played aloud and repeated), or MIDI clock;
- choose **Calm**, **Pulse**, or **Spatial** for each room. Rooms share one
  source and keep their own response;
- close the sheet to keep it running, or **Stop and restore** the exact opening
  room state. A running room shows what it is listening to and a Stop button.

On iPhone and iPad, leaving LumenDesk or locking the screen stops Live and puts
the lights back. It offers to resume on the same source when you return, and
never switches to the microphone by itself.

Audio analysis is local and is not retained. The simplified surface does not
expose cue stacks, timelines, MIDI mapping, beat-map authoring, schedules, or
unattended automation.

## Supported local hardware

- LIFX LAN bulbs and the LIFX SuperColor Luna matrix
- Govee LAN lights, including recognized RGBIC segment and fixed-zone models
- Nanoleaf Shapes and Aurora, including pairing, controller layouts, per-panel
  designs, and live panel output
- Nanoleaf Essentials Wi-Fi bulbs (NL75 A19/E26), [paired from the Nanoleaf
  app](#pairing-nanoleaf) and driven over the same local API as a single
  color/white emitter

Unknown or partially reported hardware falls back to a safe single-color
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
remain in Keychain and never enter SQLite backups or exported files. Restoring
checks the file first, says how many of its lights are known here, and keeps the
result on the Backup page. A file that is damaged, from a newer version, or
cannot be saved changes nothing.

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

The CI workflow also builds a generic iOS device target, runs static analysis,
and runs the touch tests in `LumenDeskUITests` on iPhone and iPad simulators.
Those launch the app over simulated lights and storage of their own:

```sh
xcodebuild \
  -project LumenDesk.xcodeproj \
  -scheme LumenDeskUITests \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  test
```

LAN discovery, permissions, VoiceOver, and real fixture rendering still require
device-level verification. The state of the iPhone and iPad work, and the
device checks it still needs, are in
[`docs/ios-usability-release-assessment.md`](docs/ios-usability-release-assessment.md).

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

- `RoomCanvasView.swift` and `Views/RoomCanvas/` — room session and
  navigation, live canvas, selection inspector, status and the Look shelf
- `LookComposerView.swift`, `AddLightsView.swift`, `RoomLiveView.swift` — the
  composer, the staged setup flow and Live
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
