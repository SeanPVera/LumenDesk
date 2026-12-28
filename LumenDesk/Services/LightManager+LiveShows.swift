import Foundation
import SwiftUI

// MARK: - Live shows
//
// A show is a room, a response and one particular audio source. All three are
// remembered together, so anything that has to stop a show and bring it back
// (the Sample Room, a trip to the background) brings back that show, or stops
// for good and says so. It never continues on a different source.

struct LiveShow: Equatable {
    let scope: LightScope
    let configuration: MusicModeConfiguration
    let capture: MusicCapturePreference
    let reducedMotion: Bool

    /// What it listens to, by name.
    var sourceName: String {
        configuration.usesSyntheticDemoPattern ? "Sample rhythm" : LiveGuidance.sourceName(capture)
    }
}

extension MusicModeConfiguration {
    /// This configuration playing `preset`: the preset's show, over the
    /// timing, playback and flash-safety settings that belong to the person
    /// and their lights rather than to any one response.
    func responding(as preset: MusicModePreset) -> MusicModeConfiguration {
        guard preset != .custom else { return self }
        var value = MusicModeConfiguration.configuration(for: preset).preservingRoomCalibration(from: self)
        value.restorePreviousState = true
        value.photosensitivitySafeMode = photosensitivitySafeMode
        value.usesSyntheticDemoPattern = usesSyntheticDemoPattern
        if photosensitivitySafeMode {
            value.allowsFlashes = false
            value.flashIntensity = 0
            value.maximumFlashFrequency = 0
        } else {
            // The person's limits are a ceiling. A response may flash less
            // than they allow, and one that never flashes still doesn't.
            value.allowsFlashes = allowsFlashes
            value.flashIntensity = min(value.flashIntensity, flashIntensity)
            value.maximumFlashFrequency = min(value.maximumFlashFrequency, maximumFlashFrequency)
        }
        return value.normalized()
    }
}

extension LightManager {
    // MARK: One response per room

    /// What Live plays in this scope: the response the room was given, or the
    /// app-wide configuration when it has none of its own.
    func musicConfiguration(for scope: LightScope) -> MusicModeConfiguration {
        guard let preset = roomMusicPresets[topologyKey(for: scope)] else { return musicModeConfiguration }
        return musicModeConfiguration.responding(as: preset)
    }

    func musicPreset(for scope: LightScope) -> MusicModePreset {
        roomMusicPresets[topologyKey(for: scope)] ?? musicModeConfiguration.preset
    }

    /// Changes one room's response. A show running in another room keeps its
    /// own.
    func setMusicPreset(_ preset: MusicModePreset, for scope: LightScope) {
        guard preset != .custom else { return }
        roomMusicPresets[topologyKey(for: scope)] = preset
        persistApplicationState()
        refreshMusicSession(scope)
    }

    // MARK: Running shows

    func liveShow(for scope: LightScope) -> LiveShow? {
        guard activeEffects[scope] == "music-pulse" else { return nil }
        return effectRuns[scope]?.liveShow
    }

    var liveShows: [LiveShow] {
        effectRuns.keys.compactMap(liveShow(for:))
            .sorted { scopeDisplayName($0.scope) < scopeDisplayName($1.scope) }
    }

    /// Why this source can't start here: rooms share one, and another room is
    /// using a different one. Nil when it can.
    func liveSourceConflict(_ capture: MusicCapturePreference, for scope: LightScope) -> String? {
        guard !isDemoMode, !musicModeController.canStartCapture(capture, replacing: scope),
              let other = liveShows.first(where: { $0.scope != scope && $0.capture != capture }) else { return nil }
        return "\(scopeDisplayName(other.scope)) is live on \(other.sourceName). Rooms share one source: use the same one here, or stop that room first."
    }

    /// Starts a show again on the source it had. If that source is gone the
    /// start fails, the room is left as it is, and the person is told.
    func resumeLiveShow(_ show: LiveShow) {
        startMusicMode(configuration: show.configuration, scope: show.scope,
                       reducedMotion: show.reducedMotion, capture: show.capture)
    }

    // MARK: Background and lock

    /// The app is leaving the screen, where the system will stop its audio and
    /// timers without warning. Every show ends properly instead: the lights go
    /// back, and what was playing is kept so it can be resumed by choice.
    func suspendLiveShows() {
        guard !isDemoMode else { return }
        let shows = liveShows
        guard !shows.isEmpty else { return }
        for show in shows {
            effectRuns[show.scope]?.restorePreviousState = true
            stopEffect(scope: show.scope, restore: true)
        }
        suspendedLiveShows = shows
        logActivity(.system, title: "Live stopped in the background",
                    detail: shows.map { "\(scopeDisplayName($0.scope)) on \($0.sourceName)" }.joined(separator: ", "))
    }

    func resumeSuspendedLiveShows() {
        let shows = suspendedLiveShows
        suspendedLiveShows = []
        for show in shows { resumeLiveShow(show) }
    }

    func dismissSuspendedLiveShows() { suspendedLiveShows = [] }

    /// "Live stopped in Bedroom when LumenDesk left the screen…"
    var suspendedLiveMessage: String? {
        guard !suspendedLiveShows.isEmpty else { return nil }
        let rooms = suspendedLiveShows.map { scopeDisplayName($0.scope) }.joined(separator: " and ")
        return "Live stopped in \(rooms) when LumenDesk left the screen. The lights are back to how they were."
    }
}
