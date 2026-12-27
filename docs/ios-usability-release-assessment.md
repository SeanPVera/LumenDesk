# iPhone and iPad usability: release assessment

Findings LD-01 to LD-30, worked from revision 764cd12.

**Recommendation: do not release yet.** Every finding has an implementation, and
the behaviour behind the serious ones is covered by tests that fail on the old
code. No screen has been seen on an iPhone, an iPad or a simulator, because the
work was done on Linux without Xcode. LD-01 and LD-16 are P0 and are questions
about a screen, so they stay unverified until someone runs them.

## What clears it

1. The macOS test suite, static analysis, asset checks and generic iOS build pass
   in CI. None of them has run on this change, and the real SwiftUI may reject
   something the stand-ins accepted.
2. `LumenDeskUITests` passes on an iPhone simulator. It has been type-checked
   against a stand-in and never run, so expect to adjust a query or two.
3. Someone looks at the Composer, pairing, Live, setup and a painter at 375, 390
   and 430 points, in the narrowest iPad window, and at the largest text size.
4. The signed-device checks below, at least 1 to 6.

## What was run

The checks ran the repository's own sources and XCTest files on Linux, compiled
against stand-ins for Apple's frameworks, once as macOS and once as iOS. That
proves logic: which lights are sent what, what is stored, what the words say. It
draws nothing and proves nothing about layout, touch or VoiceOver.

| Check | Result |
|---|---|
| Unit tests, macOS code paths | 721 ran, 717 passed. The 4 others also fail on the untouched revision here: three need media files this machine can't make, one needs the Mac's event loop |
| New regressions (94 tests, in the total above) | All passed |
| New and related tests, iOS code paths | 153 ran, 153 passed (`LiveRoomTests` runs only as macOS) |
| Same requirements stated against revision 764cd12 | 22 checks failed, covering LD-09 to LD-14, LD-17 to LD-20, LD-24, LD-25, LD-27 and LD-28 |
| Both platforms compile against the stand-ins | Passed |
| `python3 scripts/audit_lighting_themes.py`, and `THEME_CATALOG.md` current | Passed |
| `git diff --check`, Swift syntax of every file, both property lists | Passed |
| XcodeGen 2.49.0 regeneration | Reproduces the committed project; 210 lines added, none removed |
| `testMIDIReadsEveryPacket…`, `IlsBundleTests`, the hosted editor test, rendered captures | Not run: no MIDI, CryptoKit or AppKit here |
| `xcodebuild` test, analyze and iOS build; `actool`; `scripts/package_ios.sh`; simulator tests | Not run: no Xcode |

Existing tests that described behaviour these findings call wrong were rewritten,
each with its reason beside it: a connection check no longer ends as Applied when
the light shows something else; an outside change is confirmed only by a reply that
follows the command; a painter's draft no longer overwrites the applied layout; a
new colour flattens a saved layout only once agreed to; a light outside the chosen
scope is neither previewed nor saved; a preview skips lights that aren't answering;
and an empty room selection is none, not all.

## Findings

**Behaviour** is what the unit tests establish. **Screen** is what only a
simulator or device can. "Not seen" means implemented and never looked at.

| ID | P | Evidence in 764cd12 | Implementation | Behaviour | Screen | Where |
|---|---|---|---|---|---|---|
| LD-13 | 0 | Reproduced: Back wrote a stored layout, or started a hold | Only Apply installs a layout. Leaving keeps a draft and ends that painter's own preview | Verified | Not seen | `LightManager+Studios`; `EditorExitTests` |
| LD-10 | 0 | Reproduced: no lights, never answered, cancelled and unreadable layouts all read Confirmed | Confirmed needs a matching reading after the send. Seven states, with counts | Verified | Not seen | `CommandCoordinator`, `RoomStatus`; `CommandTruthTests` |
| LD-25 | 0 | Reproduced: create, update and duplicate reported success on a full disk | Stored first, shown second. Unsaved, Try again, Export a copy | Verified, including reopening | Not seen | `commitDurably`; `LookSavingTests` |
| LD-16 | 0 | In source: 540-point rows and a 520-point stage | Cards under 640 points, folded picture, Save and Close always in the header | Draft rules verified | **Unverified** | `LookComposerView`; `RoomSmokeTests` |
| LD-01 | 0 | In source: a tap set a value; nothing pushed a page. Not observed on a phone | One route for every way into a room; stack when compact, split view when wide | Route verified | **Unverified** | `RoomCanvasSession`; `RoomSessionTests`, `RoomSmokeTests` |
| LD-02 | 1 | In source: first run searched on opening | Asks first; ten outcomes, one retry, Settings only where it helps | Verified | Not seen | `DiscoveryOutcome`; `RoomSetupTests` |
| LD-03 | 1 | In source: 420-point minimum on iOS | Width removed, fields reflow, one pinned action, Essentials named | Model list verified | Not seen | `NanoleafPairingView` |
| LD-04 | 1 | In source: rooms, moves and names saved as you went | A draft, committed once | Verified | Not seen | `RoomSetupDraft`, `AddLightsView`; `RoomSetupTests` |
| LD-05 | 1 | In source: pairing and placement each had a room | One destination | Verified | Not seen | as above |
| LD-06 | 1 | In source: a name saved only on Return | All names commit together; silent lights counted | Verified | Not seen | as above |
| LD-07 | 1 | In source: a tap toggled one light in a set | A tap aims at one light. Select adds more | Verified | Not seen | `RoomSessionTests` |
| LD-08 | 1 | In source: controls at the end of a long page | Pinned name, power and brightness; status opens the values and both answers; big rooms get more rows | Placement verified | Not seen | `RoomControls`; `AccessibilityTests` |
| LD-09 | 1 | Reproduced: None resolved to every light | `RoomTarget` keeps none and whole room apart | Verified | Not seen | `RoomSessionTests` |
| LD-11 | 1 | Reproduced: an old reading cleared a failed change | Check connection and Retry are separate; retry goes only to failures | Verified | Not seen | `CommandTruthTests` |
| LD-12 | 1 | Reproduced: undiscovered lights vanished | Names and places kept; "1 of 2 responding" | Verified | Not seen | `KnownFixture`; `CommandTruthTests` |
| LD-17 | 1 | Reproduced: hidden lights were still sent the preview | Scope limits output, not only the list | Verified | Not seen | `LookDraft`; `LookSavingTests` |
| LD-18 | 1 | Reproduced: recolouring switched a light on | Power is its own choice; layouts need agreement to flatten | Verified | Not seen | as above |
| LD-19 | 1 | Reproduced: 44% went back to 55% | Previews have an owner and give up lights changed since | Verified | Not seen | `LightManager+LookDrafts`; `LookPreviewTests` |
| LD-20 | 1 | Reproduced: a preview ran on no light | Stays off with a reason; counts reached, confirmed, skipped | Verified | Not seen | as above |
| LD-22 | 1 | In source: desktop wording and one generic failure on iOS | Guidance and recovery for each source and platform | Wording verified | Not seen | `LiveGuidance`; `LiveRoomTests` |
| LD-23 | 1 | In source: closing said nothing about the show; the Sample Room restarted on the default source | Keep running or Stop and restore; indicator on the room; stops on lock and resumes by choice | Verified, except iOS lifecycle | **Unverified** | `LightManager+LiveShows`; `LiveRoomTests` |
| LD-24 | 1 | Reproduced: one preset for every room | A response per room, one shared source; Off locked while running, with the reason | Verified | Not seen | as above |
| LD-26 | 1 | In source: alerts attached behind the sheet | Confirmations on the front sheet; the result stays on the Backup page | Verified | Not seen | `ConfirmationCoordinator`; `RecoveryTests` |
| LD-27 | 1 | Reproduced: a room went without asking | Always asks, names the lights; Recently deleted; Previous versions | Verified | Not seen | `RecoveryTests` |
| LD-28 | 1 | Reproduced: 3.2:1 on the main button | 4.8:1; 44-point areas; text styles that scale; names and values | Contrast and placement verified | **Unverified** | `PolarTokens`, `PolarComponents`; `AccessibilityTests` |
| LD-14 | 2 | Reproduced for LIFX models; in source for the room's 9,000 K slider | A range per model; groups held to what all can show, and why | Verified | Not seen | `LightTemperature`; `AccessibilityTests` |
| LD-15 | 2 | In source: three painters, three rules | One Apply and Discard row; a draft per light | Govee and Luna verified | Not seen | `LightDraftBar`; `EditorExitTests` |
| LD-21 | 2 | In source: 14 of 49 palettes | All of them, searchable; Revert restores palette, name and rows | Verified | Not seen | `LookSavingTests` |
| LD-29 | 2 | In source: drags with no minimum distance. Not observed | System sliders, tap-only wall, dragging only in Arrange, VoiceOver moves | None possible here | **Unverified** | `PolarTouchSlider`; `RoomSmokeTests` |
| LD-30 | 2 | In source: Done drawn over the last tab. Not observed | A list of six pages on iOS; Done has its own space | None possible here | **Unverified** | `RoomCanvasSettingsView`; `RoomSmokeTests` |

No finding turned out to be already fixed. One more defect surfaced while testing:
for the 120 ms a brightness slider waits before sending, the light still read
Confirmed at its new level. It now reads Pending.

## Choices worth a second look

- **iOS stops Live on lock.** Lights are restored in about two seconds of
  background time. iOS usually grants more; nothing here proves it.
- **A drag no longer selects several Nanoleaf panels on touch.** It scrolls. Taps,
  All, None, Invert and groups remain.
- **People who finished setup but have no rooms** press Find lights once after
  updating. Everyone with rooms is searched for as before.
- **LIFX white ranges** come from LIFX's public product list. Newer firmware
  widens some, and LumenDesk doesn't read the version, so it stays inside.
- **Glide bars and the Uplighter** still write as you paint. They have no draft,
  and their pages say so.
- **A Nanoleaf bulb has no pairing button.** The text says to look for a local
  pairing option in the Nanoleaf app. That is not confirmed.

## Signed-device checks

Needs a development-signed build, not the unsigned IPA: an unsigned archive says
nothing about permissions or entitlements. Use lights you don't mind changing.

| # | Check | Pass when |
|---|---|---|
| 1 | Delete the app, install, open. Tap Find lights, wait ten seconds at the Local Network prompt, then Allow | Nothing asks before the tap. Lights appear without a second tap |
| 2 | The same, but Don't Allow. Then turn it on in Settings and return | The screen names Local Network and offers Settings; it searches again by itself. Note whether the denial is detected or reads "No lights answered": the first relies on an mDNS error code not seen on a device |
| 3 | With one LIFX and one Govee light on Wi-Fi that drops broadcast (guest or mesh) | Both are still found by the address sweep |
| 4 | Enter a room, tap one light, dim it, Back, same room again, rotate, then a one-third iPad window | Only that light changes. Every tap opens the room. The place survives each change of width |
| 5 | Off light, Govee and LIFX: preview a colour for it, save, recall. Then preview and restore a segment layout | It stays off throughout. Whether a Govee light lights up when sent a colour while off is unknown |
| 6 | Paint a stored-layout strip and a streamed curtain. Back, Next, swipe, then Apply and wait a minute | Nothing changes before Apply. After it the curtain holds its layout |
| 7 | Pair Shapes, Aurora and an Essentials bulb, once from an address with the keyboard up | Start, Stop trying and Done stay visible. Cancelling setup leaves it paired and moves nothing |
| 8 | Unplug one of four lights, change all, plug it in, Retry | Only that light is sent the change |
| 9 | Live on the microphone: close the sheet, lock, unlock, take a call, connect headphones; then with a file | Lights go back on lock. Resume uses the same source. The microphone never starts by itself |
| 10 | VoiceOver through setup, a room, the Composer and Stop; then the largest text size | Each control says its name, value and target. Preview results are spoken. Nothing is cut off |
| 11 | Start scrolls on an orb, a slider thumb, the white-point dial and the wall | The page moves and no light does |
