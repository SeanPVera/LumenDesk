import Foundation

/// What to do for each Live source, in the words of the device it runs on.
/// The two platforms listen in different ways, so neither text mentions the
/// other's permissions, keys or features.
enum LiveGuidance {
    enum Platform {
        case mac, touch

        static var current: Platform {
            #if os(macOS)
            return .mac
            #else
            return .touch
            #endif
        }
    }

    static func sourceName(_ capture: MusicCapturePreference, platform: Platform = .current) -> String {
        switch capture {
        case .platformDefault: return platform == .mac ? "System audio" : "Microphone"
        case .file(let url): return url.lastPathComponent
        case .midiClock: return "MIDI clock"
        }
    }

    enum Source: CaseIterable, Identifiable {
        case platform, file, midiClock
        var id: Self { self }

        init(_ capture: MusicCapturePreference) {
            switch capture {
            case .platformDefault: self = .platform
            case .file: self = .file
            case .midiClock: self = .midiClock
            }
        }

        func title(platform: Platform = .current) -> String {
            switch self {
            case .platform: return LiveGuidance.sourceName(.platformDefault, platform: platform)
            case .file: return "Audio file"
            case .midiClock: return "MIDI clock"
            }
        }

        var symbol: String {
            switch self {
            case .platform: return "waveform"
            case .file: return "music.note"
            case .midiClock: return "metronome"
            }
        }
    }

    static func instructions(for source: Source, inSampleRoom: Bool = false, platform: Platform = .current) -> String {
        switch (source, platform) {
        case (.platform, _) where inSampleRoom:
            return "The Sample Room plays a made-up rhythm on simulated lights. It opens no audio source."
        case (.platform, .mac):
            return "Follows whatever this Mac is playing. macOS asks for Screen & System Audio Recording the first time. Nothing is recorded or kept."
        case (.platform, .touch):
            return "Listens to the room through this device\u{2019}s microphone, so play the music out loud nearby; it can\u{2019}t hear headphones. You\u{2019}ll be asked to allow the microphone the first time. Nothing is recorded or kept."
        case (.file, _):
            return "Plays the file you choose out loud on this device and starts it again when it ends, until you stop. DRM-protected tracks can\u{2019}t be opened."
        case (.midiClock, .mac):
            return "Follows MIDI clock from a DAW, sequencer or drum machine connected to this Mac. The lights wait until it starts playing."
        case (.midiClock, .touch):
            return "Follows MIDI clock from a sequencer or drum machine connected to this device, or from another app sending it. The lights wait until it starts playing."
        }
    }

    /// What ends a show without anyone pressing Stop.
    static func endingNote(platform: Platform = .current) -> String {
        switch platform {
        case .mac:
            return "Live keeps running when you close this. Stopping puts the lights back to how they were."
        case .touch:
            return "Live keeps running when you close this. Leaving LumenDesk or locking the screen stops it and puts the lights back; you can resume when you return."
        }
    }
}

/// Why a show could not start in a room, shown where Start was pressed.
struct LiveStartFailure: Equatable {
    let scope: LightScope
    let capture: MusicCapturePreference
    let message: String
    /// The system's settings are where this gets fixed.
    let opensSettings: Bool
}
