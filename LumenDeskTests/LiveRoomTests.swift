import XCTest
@testable import LumenDesk

private final class SilentCapture: SystemAudioCapturing {
    var onFailure: (() -> Void)?
    var completion: ((SystemAudioStartResult) -> Void)?
    var starts = 0
    var result: SystemAudioStartResult = .started
    func start(completion: @escaping (SystemAudioStartResult) -> Void) {
        starts += 1
        completion(result)
    }
    func stop() {}
}

/// Live in a room: the source it says it has, its own response, and stopping
/// it properly. No microphone or system audio is opened. (LD-22 to LD-24)
@MainActor
final class LiveRoomTests: XCTestCase {
    private func rig(_ capture: SilentCapture) -> LightRig {
        LightRig(music: AudioReactiveSessionController(captureService: AudioCaptureService(makeSystemAudioCapture: { _ in capture })))
    }

    private func start(_ rig: LightRig, _ room: Room, capture: MusicCapturePreference = .platformDefault) {
        let scope = LightScope.room(room.id)
        rig.manager.startMusicMode(configuration: rig.manager.musicConfiguration(for: scope), scope: scope, capture: capture)
    }

    // MARK: LD-24

    func testChangingOneRoomsResponseLeavesTheOtherAlone() async throws {
        let rig = rig(SilentCapture())
        let bedroom = try rig.room("Bedroom", [try await rig.addLIFX("Bedside")])
        let lounge = try rig.room("Lounge", [try await rig.addLIFX("Sofa")])
        defer { rig.manager.stopAllEffects(restore: false) }
        rig.manager.setMusicPreset(.ambient, for: .room(bedroom.id))
        rig.manager.setMusicPreset(.cinematic, for: .room(lounge.id))
        start(rig, bedroom)
        start(rig, lounge)
        XCTAssertEqual(rig.manager.liveShows.count, 2)

        rig.manager.setMusicPreset(.balanced, for: .room(bedroom.id))
        XCTAssertEqual(rig.manager.liveShow(for: .room(bedroom.id))?.configuration.preset, .balanced)
        XCTAssertEqual(rig.manager.liveShow(for: .room(lounge.id))?.configuration.preset, .cinematic)

        let next = rig.relaunched().manager
        XCTAssertEqual(next.musicPreset(for: .room(bedroom.id)), .balanced)
        XCTAssertEqual(next.musicPreset(for: .room(lounge.id)), .cinematic)
    }

    func testARoomsResponseNeverLoosensFlashSafety() {
        let rig = LightRig()
        let scope = LightScope.room(UUID())
        XCTAssertTrue(rig.manager.musicModeConfiguration.photosensitivitySafeMode, "On by default")
        for preset in MusicModePreset.allCases where preset != .custom {
            rig.manager.setMusicPreset(preset, for: scope)
            let configuration = rig.manager.musicConfiguration(for: scope)
            XCTAssertTrue(configuration.photosensitivitySafeMode, "\(preset)")
            XCTAssertFalse(configuration.allowsFlashes, "\(preset)")
            XCTAssertEqual(configuration.flashIntensity, 0, "\(preset)")
        }
    }

    func testRoomsShareOneSourceAndASecondIsExplained() async throws {
        let rig = rig(SilentCapture())
        let bedroom = try rig.room("Bedroom", [try await rig.addLIFX("Bedside")])
        let lounge = try rig.room("Lounge", [try await rig.addLIFX("Sofa")])
        defer { rig.manager.stopAllEffects(restore: false) }
        start(rig, bedroom)
        XCTAssertNil(rig.manager.liveSourceConflict(.platformDefault, for: .room(lounge.id)))
        let why = try XCTUnwrap(rig.manager.liveSourceConflict(.midiClock, for: .room(lounge.id)))
        XCTAssertTrue(why.contains("Bedroom") && why.contains("System audio"), why)

        start(rig, lounge, capture: .midiClock)
        XCTAssertNil(rig.manager.liveShow(for: .room(lounge.id)))
        XCTAssertEqual(rig.manager.liveFailure?.scope, .room(lounge.id))
        XCTAssertNotNil(rig.manager.liveShow(for: .room(bedroom.id)), "The room that was running still is")
    }

    func testARunningShowOffersOnlyTheRolesItCanChange() {
        XCTAssertEqual(FixtureRole.selectable(whileRunning: false, current: .off), FixtureRole.allCases)
        XCTAssertFalse(FixtureRole.selectable(whileRunning: true, current: .wash).contains(.off))
        XCTAssertEqual(FixtureRole.selectable(whileRunning: true, current: .off), [.off])
    }

    // MARK: LD-23

    func testAShowKnowsItsSourceAndStopPutsTheLightsBack() async throws {
        let rig = rig(SilentCapture())
        let light = try await rig.addLIFX("Bedside", on: false, brightness: 0.55)
        let bedroom = try rig.room("Bedroom", [light])
        start(rig, bedroom)
        XCTAssertEqual(rig.manager.liveShow(for: .room(bedroom.id))?.sourceName, "System audio")
        XCTAssertTrue(light.isOn)
        rig.manager.stopEffect(scope: .room(bedroom.id), restore: true)
        XCTAssertNil(rig.manager.liveShow(for: .room(bedroom.id)))
        XCTAssertFalse(light.isOn)
        XCTAssertEqual(light.brightness, 0.55, accuracy: 0.001)
    }

    func testTheSampleRoomGivesBackTheSameSourceAndNeverGuessesOne() async throws {
        let capture = SilentCapture()
        let rig = rig(capture)
        let bedroom = try rig.room("Bedroom", [try await rig.addLIFX("Bedside")])
        defer { rig.manager.stopAllEffects(restore: false) }
        start(rig, bedroom)
        XCTAssertEqual(capture.starts, 1)
        rig.manager.enterDemoMode()
        XCTAssertTrue(rig.manager.liveShows.isEmpty)
        rig.manager.exitDemoMode()
        XCTAssertEqual(rig.manager.liveShow(for: .room(bedroom.id))?.capture, .platformDefault)
        rig.manager.stopAllEffects(restore: true)

        // A file that has gone: the show ends and says so. It does not carry
        // on listening to something nobody chose.
        capture.starts = 0
        let missing = URL(fileURLWithPath: "/nonexistent/song.m4a")
        rig.manager.resumeLiveShow(LiveShow(scope: .room(bedroom.id), configuration: .configuration(for: .balanced),
                                            capture: .file(missing), reducedMotion: false))
        try await rig.waitUntil("the failure") { rig.manager.liveFailure != nil }
        XCTAssertNil(rig.manager.liveShow(for: .room(bedroom.id)))
        XCTAssertEqual(rig.manager.liveFailure?.capture, .file(missing))
        XCTAssertEqual(capture.starts, 0)
    }

    func testLeavingTheScreenStopsRestoresAndResumesOnlyByChoice() async throws {
        let capture = SilentCapture()
        let rig = rig(capture)
        let light = try await rig.addLIFX("Bedside", brightness: 0.55)
        let bedroom = try rig.room("Bedroom", [light])
        defer { rig.manager.stopAllEffects(restore: false) }
        start(rig, bedroom)
        light.brightness = 1

        rig.manager.suspendLiveShows()
        XCTAssertTrue(rig.manager.liveShows.isEmpty)
        XCTAssertEqual(light.brightness, 0.55, accuracy: 0.001)
        XCTAssertEqual(rig.manager.suspendedLiveShows.map(\.capture), [.platformDefault])
        XCTAssertEqual(rig.manager.suspendedLiveMessage?.contains("Bedroom"), true)
        try await rig.settle()
        XCTAssertEqual(capture.starts, 1, "Coming back doesn't start listening by itself")

        rig.manager.resumeSuspendedLiveShows()
        XCTAssertEqual(capture.starts, 2)
        XCTAssertNotNil(rig.manager.liveShow(for: .room(bedroom.id)))
        XCTAssertTrue(rig.manager.suspendedLiveShows.isEmpty)
    }

    // MARK: LD-22

    func testADeniedSourcePutsTheLightsBackAndPointsAtSettings() async throws {
        let capture = SilentCapture()
        capture.result = .needsScreenRecording
        let rig = rig(capture)
        let light = try await rig.addLIFX("Bedside", on: false)
        let bedroom = try rig.room("Bedroom", [light])
        start(rig, bedroom)
        try await rig.waitUntil("the failure") { rig.manager.liveFailure != nil }
        XCTAssertEqual(rig.manager.liveFailure?.opensSettings, true)
        XCTAssertFalse(light.isOn)
        XCTAssertNil(rig.manager.liveShow(for: .room(bedroom.id)))
    }

    func testAMissingFileOrMIDISourceIsNotAPermissionProblem() {
        let rig = LightRig()
        let file = rig.manager.musicModeFailureMessage(for: .unavailable, capture: .file(URL(fileURLWithPath: "/tmp/Song.wav")))
        XCTAssertTrue(file.contains("Song.wav"), file)
        let midi = rig.manager.musicModeFailureMessage(for: .unavailable, capture: .midiClock)
        XCTAssertTrue(midi.contains("MIDI"), midi)
        for message in [file, midi] { XCTAssertFalse(message.lowercased().contains("microphone")) }
    }

    func testTouchGuidanceNeverMentionsTheDesktop() {
        for source in LiveGuidance.Source.allCases {
            let text = LiveGuidance.instructions(for: source, platform: .touch) + source.title(platform: .touch)
            for word in ["Mac", "macOS", "Screen", "System audio", "\u{2318}", "DAW", "click"] {
                XCTAssertFalse(text.contains(word), "\(source): \(word)")
            }
            XCTAssertNotEqual(LiveGuidance.instructions(for: source, inSampleRoom: true, platform: .touch), "")
        }
        XCTAssertEqual(Set(LiveGuidance.Source.allCases.map { LiveGuidance.instructions(for: $0, platform: .touch) }).count, 3)
        XCTAssertTrue(LiveGuidance.instructions(for: .platform, platform: .touch).contains("microphone"))
        XCTAssertTrue(LiveGuidance.instructions(for: .file).contains("starts it again"))
        XCTAssertTrue(LiveGuidance.endingNote(platform: .touch).contains("locking the screen"))
        XCTAssertEqual(LiveGuidance.sourceName(.platformDefault, platform: .touch), "Microphone")
    }
}
