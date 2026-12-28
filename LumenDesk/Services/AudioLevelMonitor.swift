import AVFoundation
import Accelerate
#if os(macOS)
import CoreServices
import ScreenCaptureKit
#endif
import CoreMIDI

struct AudioReactiveSnapshot: Equatable {
    var level: Double = 0
    var beat: Double = 0
    var kick: Double = 0
    var snare: Double = 0
    var percussion: Double = 0
    var bass: Double = 0
    var mids: Double = 0
    var highs: Double = 0
    var energy: Double = 0
    var mood: Double = 0.5
    var confidence: Double = 0
    // Fast-attack / slow-decay envelope that spikes on every onset — the
    // "heartbeat" the light show pulses brightness to. Once a tempo is locked
    // its decay is a fraction of the beat interval, so the pulse breathes with
    // the song instead of at one fixed rate.
    var pulse: Double = 0
    // 0…1 strength of a sustained high-intensity section. Choreography treats
    // this as evidence, not as a guaranteed musical "drop."
    var drop: Double = 0
    // Monotonic count of beats. Once the tempo is locked these come from the
    // predicted beat grid, not from raw onsets, so choreography steps once per
    // musical beat rather than once per hi-hat.
    var beatCount: Int = 0
    /// Detected tempo in BPM, or 0 when no tempo is locked.
    var tempo: Double = 0
    /// Seconds per beat, or 0 when no tempo is locked.
    var beatInterval: TimeInterval = 0
    /// 0…1 confidence in the tempo estimate, reported even when unlocked so
    /// choreography can cross-fade between musical and energy-driven behavior.
    var beatConfidence: Double = 0
    /// Host-clock time of the most recent beat on the predicted grid, or 0.
    /// Renderers extrapolate their own beat phase from this and `beatInterval`
    /// so beat timing is limited by their frame clock, not by analysis latency.
    var beatReferenceTime: TimeInterval = 0
    /// Position of `beatReferenceTime` inside an assumed four-beat bar.
    var beatInBar: Int = 0
    /// True once the grid is trustworthy enough to choreograph against.
    var isTempoLocked: Bool = false
    var metre: Int = 4
    var metreConfidence: Double = 0
    var timeFeel: TimeFeel = .straight
    var feltInterval: TimeInterval = 0
    var feltTempo: Double = 0
    /// 0 is left, 1 is right, 0.5 is centered or mono.
    var stereo: Double = 0.5
    var chroma: [Double] = Array(repeating: 0, count: 12)
    var spectrum: [Double] = Array(repeating: 0, count: 32)
    var phrasePosition: Int = 0
    var energySlope: Double = 0
    var sourceDescription: String = "Microphone input"
    /// Last analyzed sample on the monotonic host clock, not UI publication time.
    var analysisTimestamp: TimeInterval? = nil
    var analysisCompletedAt: TimeInterval? = nil
    var freshnessGrace: TimeInterval = 0.25
    var rawRMS: Double = 0
    var onset: Double = 0
    var gridBeatPosition: Int? = nil
    var analyzedSamples: Int64 = 0
    var droppedBuffers: Int = 0
    var inputChannels: Int? = nil
    /// 0…1 energy of the current bar, known in advance when a beat map plays.
    var barEnergy: Double? = nil
    /// True when the grid fields come from a beat map rather than live inference.
    var beatMapActive: Bool = false

    /// Stop extrapolating stale capture. Preserve beat count and theme; decay
    /// musical evidence over one second, then let the existing silence policy settle.
    func fresh(at timestamp: TimeInterval) -> AudioReactiveSnapshot {
        guard let analysisTimestamp else { return self } // explicit synthetic snapshots
        let age = max(0, timestamp - analysisTimestamp)
        let weight = max(0, min(1, 1 - (age - freshnessGrace) / 1.0))
        // A capture grace period applies to sustained loudness, not hits.
        // Otherwise the renderer replays a frozen transient at full strength
        // for a quarter second, shifting the crest and potentially flashing twice.
        let transientWeight = weight * exp(-age / 0.08)
        let pulseRelease = isTempoLocked && beatInterval > 0
            ? min(0.34, max(0.1, beatInterval * 0.42)) : 0.16
        var next = self
        next.level *= weight; next.energy *= weight; next.confidence *= weight
        next.beat *= transientWeight; next.kick *= transientWeight
        next.snare *= transientWeight; next.percussion *= transientWeight
        next.onset *= transientWeight
        next.pulse *= weight * exp(-age / pulseRelease)
        next.drop *= weight * exp(-age / 0.3)
        next.bass *= weight
        next.mids *= weight; next.highs *= weight; next.beatConfidence *= weight
        if weight == 0 {
            next.isTempoLocked = false; next.tempo = 0
            next.beatMapActive = false; next.barEnergy = nil
        }
        return next
    }

    /// Preserve hits between capture publications or render ticks. Only the
    /// exponential transient envelope is accumulated; loudness and the grid
    /// come from this newest snapshot, and freshness is applied when rendering.
    func retainingUnrenderedTransients(from previous: AudioReactiveSnapshot?) -> AudioReactiveSnapshot {
        guard let previous, let previousTime = previous.analysisTimestamp,
              let analysisTimestamp, previousTime <= analysisTimestamp else { return self }
        // Format changes and capture gaps can restart the sample clock while
        // host time keeps advancing. The previous stream's hit ends there.
        if analyzedSamples > 0, previous.analyzedSamples > 0,
           analyzedSamples <= previous.analyzedSamples { return self }
        if droppedBuffers > previous.droppedBuffers { return self }
        let decay = exp(-(analysisTimestamp - previousTime) / 0.08)
        var next = self
        next.beat = max(beat, previous.beat * decay)
        next.kick = max(kick, previous.kick * decay)
        next.snare = max(snare, previous.snare * decay)
        next.percussion = max(percussion, previous.percussion * decay)
        next.onset = max(onset, previous.onset * decay)
        return next
    }
}

final class AudioCaptureService {
    struct SubscriptionToken: Hashable {
        fileprivate let id: UUID
    }

    private let engine = AVAudioEngine()
    // Touched only on `analysisQueue`, which both owns the analyzer's mutable
    // state and serializes it against the capture callbacks.
    private var analyzer = MusicFeatureAnalyzer(sourceDescription: "Microphone input")
    // Mic taps deliver on the AVAudioEngine render thread while system-audio
    // taps deliver on their own capture queue; serialize both onto this queue
    // before touching the analyzer's mutable state.
    private let analysisQueue: DispatchQueue
    // ScreenCaptureKit can deliver several small buffers in a burst. Preserve
    // their continuity while bounding outstanding work by both duration and count.
    // A single in-flight slot reset the tracker on ordinary callback jitter.
    private var pendingAudioDuration: TimeInterval = 0
    private var pendingBufferCount = 0
    private var ingressGeneration = 0
    private static let maximumPendingDuration: TimeInterval = 0.25
    private static let maximumPendingBuffers = 32
    // Analysis produces a snapshot per hop (~90 Hz). The main thread only needs
    // the newest one, so publication is throttled independently — except for
    // beats, which are published immediately.
    private let publicationInterval: TimeInterval = 0.04
    private var lastPublishedHostTime = -Double.greatestFiniteMagnitude
    private var unpublishedSnapshot: AudioReactiveSnapshot?
    // Several rooms can run the same audio-reactive effect. They share one
    // capture session instead of starting a ScreenCaptureKit/AVAudioEngine
    // pipeline per room.
    private var isStarting = false
    private(set) var isRunning = false
    private var startGeneration = 0
    private var analyzerGeneration = 0 // analysisQueue only
    private let ingressLock = NSLock()
    private var droppedBuffers = 0
    private var discontinuity = false
    private var startCompletions: [(AudioStartResult) -> Void] = []
    private var snapshotSubscribers: [UUID: (AudioReactiveSnapshot) -> Void] = [:]
    var onLevel: ((Double) -> Void)?
    var onSnapshot: ((AudioReactiveSnapshot) -> Void)?
    var onCaptureFailure: (() -> Void)?
    /// The platform source stopped for a reason that has now passed (an iOS
    /// call or route change), so restarting it can succeed. Called on main.
    var onCaptureCanResume: (() -> Void)?
    #if os(iOS)
    private var micTapInstalled = false
    private var audioSessionObservers: [NSObjectProtocol] = []
    /// Set while the system holds the microphone for a call, Siri or an alarm.
    private var awaitingInterruptionEnd = false
    #endif

    #if os(macOS)
    private var systemAudioCapture: SystemAudioCapturing?
    private let makeSystemAudioCapture: (@escaping (AVAudioPCMBuffer, TimeInterval) -> Void) -> SystemAudioCapturing

    init(makeSystemAudioCapture: @escaping (@escaping (AVAudioPCMBuffer, TimeInterval) -> Void) -> SystemAudioCapturing = { SystemAudioCapture(onBuffer: $0) },
         analysisQueue: DispatchQueue = DispatchQueue(label: "LumenDesk.audioAnalysis", qos: .userInitiated)) {
        self.makeSystemAudioCapture = makeSystemAudioCapture
        self.analysisQueue = analysisQueue
    }
    #else
    init() {
        analysisQueue = DispatchQueue(label: "LumenDesk.audioAnalysis", qos: .userInitiated)
    }
    #endif
    private var playerNode: AVAudioPlayerNode?
    private var playingFile: AVAudioFile?
    private var captureMode: CaptureMode = .idle
    private var midiSource: MIDIClockSource?
    private var fileTapInstalled = false
    private var securityScopedFileURL: URL?

    // Hop features on host time for beat-map learning and alignment. Appended
    // on the analysis queue, drained on main each render tick, and bounded so
    // a stalled main thread cannot grow it.
    private let hopLogLock = NSLock()
    private var hopLog: [HopFeature] = []
    private var hopLoggingEnabled = false
    private static let maximumLoggedHops = 8_192

    /// Start or stop keeping hop features for `drainHops()`. Off by default;
    /// only beat-map following needs them.
    func setHopLogging(_ enabled: Bool) {
        hopLogLock.lock()
        hopLoggingEnabled = enabled
        if !enabled { hopLog.removeAll(keepingCapacity: false) }
        hopLogLock.unlock()
    }

    /// Hops analysed since the last call, oldest first, with `time` on the host clock.
    func drainHops() -> [HopFeature] {
        hopLogLock.lock()
        defer { hopLogLock.unlock() }
        let hops = hopLog
        hopLog.removeAll(keepingCapacity: true)
        return hops
    }

    private func logHop(_ hop: HopFeature, hostTime: TimeInterval) {
        hopLogLock.lock()
        defer { hopLogLock.unlock() }
        guard hopLoggingEnabled else { return }
        if hopLog.count >= Self.maximumLoggedHops { hopLog.removeFirst(hopLog.count / 2) }
        hopLog.append(HopFeature(time: hostTime, onset: hop.onset, kick: hop.kick, energy: hop.energy))
    }

    /// The track position audible at `hostTime`, from the player's own render
    /// clock. Nil unless a file is playing. Main thread.
    func filePlaybackPosition(at hostTime: TimeInterval) -> TimeInterval? {
        guard captureMode == .file, let player = playerNode, let file = playingFile,
              let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return nil }
        let sampleRate = playerTime.sampleRate
        let length = Double(file.length) / file.processingFormat.sampleRate
        guard sampleRate > 0, length > 0 else { return nil }
        let rendered = Double(playerTime.sampleTime) / sampleRate
        let position = rendered + (hostTime - AVAudioTime.seconds(forHostTime: nodeTime.hostTime))
        guard position >= 0 else { return nil }
        // The file loops by rescheduling, and the player's sample clock keeps counting.
        return position.truncatingRemainder(dividingBy: length)
    }

    /// A second reader for the playing file, opened while its security scope
    /// is held, for ahead-of-time analysis, plus the file's beat-map key.
    func makeAnalysisFileReader() -> (file: AVAudioFile, key: String)? {
        guard captureMode == .file, let url = playingFile?.url,
              let reader = try? AVAudioFile(forReading: url) else { return nil }
        let key = BeatMapKey.file(url: url, frames: reader.length, sampleRate: reader.processingFormat.sampleRate)
        return (reader, key)
    }

    private enum CaptureMode {
        case idle
        case live
        case file
        case midi
    }

    /// Outcome of starting the analysis source, so the caller can show the
    /// precise message. On macOS the source is system audio (ScreenCaptureKit);
    /// on iOS it is the microphone.
    enum AudioStartResult: Equatable {
        /// Capture is running and feeding the analyzer.
        case started
        /// macOS only: Screen Recording is not granted. macOS shows its prompt
        /// on the first-ever attempt; after granting, starting Music Mode again
        /// picks the grant up — permission is re-checked live on every start.
        /// Never falls back to the microphone.
        case needsScreenRecording
        /// iOS only: the microphone is switched off for LumenDesk.
        case needsMicrophone
        /// Source could not start for a non-permission reason (the microphone
        /// busy on iOS, no display, OS too old, or a capture error).
        case unavailable
    }

    @discardableResult
    func subscribe(_ subscriber: @escaping (AudioReactiveSnapshot) -> Void) -> SubscriptionToken {
        let token = SubscriptionToken(id: UUID())
        snapshotSubscribers[token.id] = subscriber
        return token
    }

    func unsubscribe(_ token: SubscriptionToken) {
        snapshotSubscribers.removeValue(forKey: token.id)
    }

    func requestAccessAndStart(completion: @escaping (AudioStartResult) -> Void) {
        if isRunning, captureMode == .live {
            completion(.started)
            return
        }
        if isStarting {
            startCompletions.append(completion)
            return
        }
        stop()
        startCompletions.append(completion)
        isStarting = true
        captureMode = .live
        startGeneration += 1
        let generation = startGeneration
        resetAnalyzer(sourceDescription: preferredSourceDescription)
        #if os(macOS)
        // macOS: system audio (Apple Music / other apps) is the SOLE source.
        // The microphone is never started here, so room noise can't pollute the
        // music analysis, and there is no silent mic fallback.
        let capture = makeSystemAudioCapture { [weak self] buffer, capturedAt in
            // SystemAudioCapture already created an owned planar buffer. Avoid
            // allocating and copying it a second time before analysis.
            self?.consume(buffer, requiresOwnedCopy: false, generation: generation, hostTime: capturedAt)
        }
        capture.onFailure = { [weak self] in
            guard let self, self.startGeneration == generation else { return }
            // Invalidate already queued publications as well as the failed tap.
            self.stop()
            self.onCaptureFailure?()
        }
        systemAudioCapture = capture
        capture.start { [weak self] result in
            guard let self else { return }
            guard self.startGeneration == generation else {
                capture.stop()
                return
            }
            let startResult: AudioStartResult
            switch result {
            case .started:
                self.setSourceDescription("System audio")
                startResult = .started
            case .needsScreenRecording:
                self.setSourceDescription("System audio unavailable — Screen Recording off")
                self.systemAudioCapture = nil
                startResult = .needsScreenRecording
            case .unavailable:
                self.setSourceDescription("System audio unavailable")
                self.systemAudioCapture = nil
                startResult = .unavailable
            }
            self.finishStart(startResult)
        }
        #else
        // iOS: microphone is the only available source (no ScreenCaptureKit).
        startMicrophone(generation: generation) { [weak self] result in
            guard let self, self.startGeneration == generation else { return }
            self.finishStart(result)
        }
        #endif
    }

    private func finishStart(_ result: AudioStartResult) {
        isStarting = false
        isRunning = result == .started
        if result == .started { captureMode = .live }
        let completions = startCompletions
        startCompletions.removeAll(keepingCapacity: true)
        for completion in completions { completion(result) }
    }

    /// The analyzer and its publication clock live on the analysis queue, so
    /// replacing or relabelling them is scheduled there rather than racing a
    /// capture callback that is already analyzing a buffer.
    private func resetAnalyzer(sourceDescription: String) {
        let generation = startGeneration
        ingressLock.lock()
        ingressGeneration = generation
        pendingAudioDuration = 0
        pendingBufferCount = 0
        droppedBuffers = 0
        discontinuity = false
        ingressLock.unlock()
        analysisQueue.async { [weak self] in
            guard let self else { return }
            self.analyzerGeneration = generation
            self.analyzer = MusicFeatureAnalyzer(sourceDescription: sourceDescription)
            self.analyzer.hopObserver = { [weak self] hop, hostTime in self?.logHop(hop, hostTime: hostTime) }
            self.lastPublishedHostTime = -Double.greatestFiniteMagnitude
            self.unpublishedSnapshot = nil
        }
    }

    private func setSourceDescription(_ description: String) {
        analysisQueue.async { [weak self] in
            self?.analyzer.sourceDescription = description
        }
    }

    private var preferredSourceDescription: String {
        #if os(macOS)
        "System audio"
        #else
        "Microphone input"
        #endif
    }

    #if os(iOS)
    private func startMicrophone(generation: Int, completion: @escaping (AudioStartResult) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(start(generation: generation) ? .started : .unavailable)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.startGeneration == generation else { return }
                    guard granted else { return completion(.needsMicrophone) }
                    completion(self.start(generation: generation) ? .started : .unavailable)
                }
            }
        default:
            completion(.needsMicrophone)
        }
    }

    @discardableResult
    private func start(generation: Int) -> Bool {
        guard !engine.isRunning else { return true }
        observeAudioSessionIfNeeded()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, options: [.mixWithOthers, .defaultToSpeaker])
        try? session.setActive(true)
        let input = engine.inputNode
        // A capture the system stopped (a call, a route change) leaves its tap
        // behind, and installing a second tap on the bus raises an exception.
        removeMicrophoneTap()
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { return false }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, time in
            let end = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) + Double(buffer.frameLength) / buffer.format.sampleRate : ProcessInfo.processInfo.systemUptime
            self?.consume(buffer, generation: generation, hostTime: end)
        }
        micTapInstalled = true

        do {
            try engine.start()
            return true
        } catch {
            removeMicrophoneTap()
            return false
        }
    }

    private func removeMicrophoneTap() {
        guard micTapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        micTapInstalled = false
    }

    private func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The system stops a running AVAudioEngine for a call, Siri, an alarm or
    /// a route change, and nothing reaches the tap to say so. Report it the
    /// way a failed system-audio capture is reported, then offer a restart as
    /// soon as the microphone can run again.
    private func observeAudioSessionIfNeeded() {
        guard audioSessionObservers.isEmpty else { return }
        let center = NotificationCenter.default
        audioSessionObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification,
                               object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
                self?.handleAudioSessionInterruption(note)
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange,
                               object: engine, queue: .main) { [weak self] _ in
                self?.handleEngineStoppedBySystem()
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                               object: nil, queue: .main) { [weak self] _ in
                self?.handleEngineStoppedBySystem()
            }
        ]
    }

    private func handleAudioSessionInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            guard captureMode == .live || captureMode == .file, isRunning else { return }
            awaitingInterruptionEnd = true
            stop()
            onCaptureFailure?()
        case .ended:
            guard awaitingInterruptionEnd else { return }
            awaitingInterruptionEnd = false
            onCaptureCanResume?()
        @unknown default:
            break
        }
    }

    /// A route or format change stops the engine immediately, and it can
    /// start again straight away on the new route.
    private func handleEngineStoppedBySystem() {
        guard captureMode == .live || captureMode == .file, isRunning, !engine.isRunning else { return }
        stop()
        onCaptureFailure?()
        onCaptureCanResume?()
    }
    #endif

    private func consume(_ buffer: AVAudioPCMBuffer, requiresOwnedCopy: Bool = true, generation: Int, hostTime: TimeInterval) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        ingressLock.lock()
        guard ingressGeneration == generation else { ingressLock.unlock(); return }
        guard pendingBufferCount < Self.maximumPendingBuffers,
              pendingBufferCount == 0 || pendingAudioDuration + duration <= Self.maximumPendingDuration else {
            droppedBuffers += 1
            discontinuity = true
            ingressLock.unlock()
            return
        }
        pendingBufferCount += 1
        pendingAudioDuration += duration
        let resetRequired = discontinuity
        let dropped = droppedBuffers
        discontinuity = false
        ingressLock.unlock()
        let analysisBuffer: AVAudioPCMBuffer
        if requiresOwnedCopy {
            guard let ownedBuffer = buffer.ownedFloatCopy() else {
                finishBuffer(duration: duration, generation: generation)
                return
            }
            analysisBuffer = ownedBuffer
        } else {
            analysisBuffer = buffer
        }
        analysisQueue.async { [weak self] in
            guard let self else { return }
            defer { self.finishBuffer(duration: duration, generation: generation) }
            guard self.analyzerGeneration == generation else { return }
            if resetRequired {
                self.analyzer.resetStream()
                self.unpublishedSnapshot = nil
            }
            guard var snapshot = self.analyzer.analyze(analysisBuffer, hostTime: hostTime) else { return }
            snapshot.analysisCompletedAt = ProcessInfo.processInfo.systemUptime
            snapshot.droppedBuffers = dropped
            let shouldPublish = snapshot.beat > 0 || hostTime - self.lastPublishedHostTime >= self.publicationInterval
            snapshot = snapshot.retainingUnrenderedTransients(from: self.unpublishedSnapshot)
            guard shouldPublish else { self.unpublishedSnapshot = snapshot; return }
            self.unpublishedSnapshot = nil
            self.lastPublishedHostTime = hostTime
            DispatchQueue.main.async { [weak self] in
                guard let self, self.startGeneration == generation else { return }
                self.onLevel?(snapshot.level)
                self.onSnapshot?(snapshot)
                for subscriber in self.snapshotSubscribers.values { subscriber(snapshot) }
            }
        }
    }

    private func finishBuffer(duration: TimeInterval, generation: Int) {
        ingressLock.lock()
        defer { ingressLock.unlock() }
        guard ingressGeneration == generation else { return }
        pendingBufferCount -= 1
        pendingAudioDuration = max(0, pendingAudioDuration - duration)
    }

    func startFromFile(url: URL, completion: @escaping (AudioStartResult) -> Void) {
        if isRunning, captureMode == .file, playingFile?.url == url {
            completion(.started)
            return
        }
        stop()
        let generation = startGeneration
        if url.startAccessingSecurityScopedResource() { securityScopedFileURL = url }
        resetAnalyzer(sourceDescription: "Audio file")
        do {
            let file = try AVAudioFile(forReading: url)
            let player = AVAudioPlayerNode()
            engine.attach(player)
            playerNode = player
            playingFile = file
            engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
            #if os(iOS)
            observeAudioSessionIfNeeded()
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, options: [.mixWithOthers])
            try? session.setActive(true)
            #endif
            player.installTap(onBus: 0, bufferSize: 1024, format: file.processingFormat) { [weak self] buffer, time in
                let end = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) + Double(buffer.frameLength) / buffer.format.sampleRate : ProcessInfo.processInfo.systemUptime
                self?.consume(buffer, generation: generation, hostTime: end)
            }
            fileTapInstalled = true
            try engine.start()
            captureMode = .file
            isRunning = true
            scheduleFileLoop()
            player.play()
            setSourceDescription("Audio file")
            completion(.started)
        } catch {
            teardownFilePlayback()
            completion(.unavailable)
        }
    }

    func startFromMIDI(completion: @escaping (AudioStartResult) -> Void) {
        if isRunning, captureMode == .midi {
            completion(.started)
            return
        }
        stop()
        let generation = startGeneration
        resetAnalyzer(sourceDescription: "MIDI clock")
        let source = MIDIClockSource { [weak self] snapshot in
            self?.publishSnapshot(snapshot, generation: generation)
        }
        guard source.start() else {
            completion(.unavailable)
            return
        }
        midiSource = source
        captureMode = .midi
        isRunning = true
        setSourceDescription("MIDI clock")
        completion(.started)
    }

    private func scheduleFileLoop() {
        guard let player = playerNode, let file = playingFile else { return }
        let generation = startGeneration
        player.scheduleFile(file, at: nil) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.captureMode == .file,
                      self.startGeneration == generation else { return }
                self.scheduleFileLoop()
            }
        }
    }

    private func teardownFilePlayback() {
        if fileTapInstalled {
            playerNode?.removeTap(onBus: 0)
            fileTapInstalled = false
        }
        playerNode?.stop()
        if let playerNode {
            engine.detach(playerNode)
        }
        playerNode = nil
        playingFile = nil
        securityScopedFileURL?.stopAccessingSecurityScopedResource()
        securityScopedFileURL = nil
        if engine.isRunning { engine.stop() }
    }

    private func publishSnapshot(_ snapshot: AudioReactiveSnapshot, generation: Int) {
        analysisQueue.async { [weak self] in
            guard let self else { return }
            let hostTime = ProcessInfo.processInfo.systemUptime
            guard !snapshot.isTempoLocked || snapshot.beat > 0 || hostTime - self.lastPublishedHostTime >= self.publicationInterval else { return }
            self.lastPublishedHostTime = hostTime
            DispatchQueue.main.async { [weak self] in
                guard let self, self.startGeneration == generation else { return }
                self.onLevel?(snapshot.level)
                self.onSnapshot?(snapshot)
                for subscriber in self.snapshotSubscribers.values { subscriber(snapshot) }
            }
        }
    }

    func stop() {
        startGeneration += 1
        isStarting = false
        isRunning = false
        startCompletions.removeAll(keepingCapacity: true)
        let mode = captureMode
        captureMode = .idle
        midiSource?.stop()
        midiSource = nil
        switch mode {
        case .file:
            teardownFilePlayback()
            #if os(iOS)
            deactivateAudioSession()
            #endif
        case .live:
            #if os(iOS)
            // The tap goes even when the system already stopped the engine,
            // or the next start would install a second one.
            removeMicrophoneTap()
            if engine.isRunning { engine.stop() }
            // Hand the route back so other apps' playback leaves the
            // play-and-record configuration the microphone needed.
            deactivateAudioSession()
            #endif
            #if os(macOS)
            systemAudioCapture?.stop()
            systemAudioCapture = nil
            #endif
        case .midi, .idle:
            break
        }
    }
}

/// Source-compatible name for saved call sites while Music Mode moves onto
/// the shared, multi-subscriber capture service.
typealias AudioLevelMonitor = AudioCaptureService

/// Follows MIDI beat clock (24 PPQ) and publishes a locked beat-grid snapshot
/// so a DAW or controller can drive Music Mode without an audio tap.
final class MIDIClockSource {
    private var client: MIDIClientRef = 0
    private var port: MIDIPortRef = 0
    private var clock = MIDIBeatClockTracker()
    private var running = false
    private let onSnapshot: (AudioReactiveSnapshot) -> Void
    private let lock = NSLock()

    init(onSnapshot: @escaping (AudioReactiveSnapshot) -> Void) {
        self.onSnapshot = onSnapshot
    }

    func start() -> Bool {
        var status = MIDIClientCreateWithBlock("LumenDesk" as CFString, &client) { _ in }
        guard status == noErr else { return false }
        status = MIDIInputPortCreateWithBlock(client, "Music Mode clock" as CFString, &port) { [weak self] packetList, _ in
            self?.handle(packetList)
        }
        guard status == noErr else {
            MIDIClientDispose(client)
            client = 0
            return false
        }
        let count = MIDIGetNumberOfSources()
        guard count > 0 else {
            MIDIPortDispose(port)
            MIDIClientDispose(client)
            port = 0
            client = 0
            return false
        }
        for index in 0..<count {
            MIDIPortConnectSource(port, MIDIGetSource(index), nil)
        }
        lock.lock()
        running = true
        clock = MIDIBeatClockTracker()
        lock.unlock()
        return true
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
    }

    private func handle(_ packetList: UnsafePointer<MIDIPacketList>) {
        lock.lock()
        guard running else { lock.unlock(); return }
        var snapshots: [AudioReactiveSnapshot] = []
        Self.forEachMessage(in: packetList) { byte, hostTime in
            let timestamp = hostTime == 0
                ? ProcessInfo.processInfo.systemUptime
                : AVAudioTime.seconds(forHostTime: hostTime)
            if let snapshot = clock.receive(byte, at: timestamp) { snapshots.append(snapshot) }
        }
        lock.unlock()
        for snapshot in snapshots { onSnapshot(snapshot) }
    }

    /// CoreMIDI can batch several variable-length packets in one callback.
    /// Walk the original storage rather than copying its first packet.
    static func forEachMessage(
        in packetList: UnsafePointer<MIDIPacketList>,
        _ receive: (UInt8, MIDITimeStamp) -> Void
    ) {
        var packet = UnsafeRawPointer(packetList)
            .advanced(by: MemoryLayout<MIDIPacketList>.offset(of: \.packet)!)
            .assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<packetList.pointee.numPackets {
            let bytes = UnsafeRawPointer(packet)
                .advanced(by: MemoryLayout<MIDIPacket>.offset(of: \.data)!)
                .assumingMemoryBound(to: UInt8.self)
            for index in 0..<Int(packet.pointee.length) {
                receive(bytes[index], packet.pointee.timeStamp)
            }
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
    }
}

/// Pure MIDI transport and tempo state, independent of connected hardware.
struct MIDIBeatClockTracker {
    private var ticks = 0
    private var lastTickTime: TimeInterval?
    private var lastBeatTime: TimeInterval?
    private var interval: TimeInterval = 0
    private var beatCount = 0
    private var transportRunning = true

    mutating func receive(_ byte: UInt8, at now: TimeInterval) -> AudioReactiveSnapshot? {
        switch byte {
        case 0xFA: // Start returns to the beginning of the song.
            ticks = 0
            beatCount = 0
            lastTickTime = nil
            lastBeatTime = nil
            interval = 0
            transportRunning = true
            return nil
        case 0xFB: // Continue preserves song position.
            lastTickTime = nil
            lastBeatTime = nil
            interval = 0
            transportRunning = true
            return nil
        case 0xFC:
            transportRunning = false
            lastTickTime = nil
            lastBeatTime = nil
            interval = 0
            return AudioReactiveSnapshot(sourceDescription: "MIDI clock stopped")
        case 0xF8:
            guard transportRunning else { return nil }
        default:
            return nil
        }
        guard now.isFinite else { return nil }
        if let lastTickTime {
            let gap = now - lastTickTime
            guard gap >= 0 else { return nil }
            if gap > max(0.25, (interval > 0 ? interval : 1.2) * 1.5) {
                lastBeatTime = nil
                interval = 0
            }
        }
        lastTickTime = now
        let isBeat = ticks == 0
        ticks = (ticks + 1) % 24
        guard isBeat else { return nil }
        // Measure all 24 ticks together. Several clock bytes may share a
        // packet timestamp; multiplying the inter-packet gap by 24 treats
        // each batch as one tick and reports a fraction of the real tempo.
        if let lastBeatTime {
            let measured = now - lastBeatTime
            interval = (0.15...1.2).contains(measured) ? measured : 0
        }
        lastBeatTime = now
        let beats = beatCount
        beatCount += 1
        let beatInterval = interval
        let beatInBar = beats % 4
        var snapshot = AudioReactiveSnapshot()
        snapshot.level = 0.55
        snapshot.beat = 1
        snapshot.kick = beatInBar == 0 ? 1 : 0.35
        snapshot.snare = beatInBar == 1 || beatInBar == 3 ? 0.9 : 0.1
        snapshot.percussion = 0.4
        snapshot.bass = 0.6
        snapshot.mids = 0.45
        snapshot.highs = 0.35
        snapshot.energy = 0.62
        snapshot.confidence = 1
        snapshot.pulse = 1
        snapshot.beatCount = beats
        snapshot.tempo = beatInterval > 0 ? 60 / beatInterval : 0
        snapshot.beatInterval = beatInterval
        snapshot.beatConfidence = beatInterval > 0 ? 1 : 0
        snapshot.beatReferenceTime = now
        snapshot.beatInBar = beatInBar
        snapshot.isTempoLocked = beatInterval > 0
        snapshot.metre = 4
        snapshot.metreConfidence = 1
        snapshot.timeFeel = .straight
        snapshot.feltInterval = beatInterval
        snapshot.feltTempo = snapshot.tempo
        snapshot.sourceDescription = "MIDI clock"
        snapshot.analysisTimestamp = now
        snapshot.freshnessGrace = max(0.25, beatInterval * 1.5)
        return snapshot
    }
}

private extension AVAudioPCMBuffer {
    /// AVAudioEngine tap memory is only valid for the duration of the callback.
    /// Copying the accepted buffer makes the asynchronous analyzer safe.
    func ownedFloatCopy() -> AVAudioPCMBuffer? {
        guard !format.isInterleaved,
              let source = floatChannelData,
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength),
              let destination = copy.floatChannelData else { return nil }
        copy.frameLength = frameLength
        let frames = Int(frameLength)
        for channel in 0..<Int(format.channelCount) {
            destination[channel].update(from: source[channel], count: frames)
        }
        return copy
    }
}

/// Turns captured audio into the musical features Music Mode choreographs to.
///
/// The analyzer runs a gapless short-time Fourier transform: incoming buffers
/// of any size are accumulated into a ring and analyzed on a fixed 512-sample
/// hop, so every sample is examined and onset times are accurate to about one
/// hop (~11 ms at 48 kHz). Every time constant is expressed in seconds and
/// applied against the hop duration, so envelopes decay at the rate they claim
/// to regardless of the capture buffer size the OS happens to choose.
///
/// Onsets are measured as half-wave-rectified flux of *log* magnitudes across
/// log-spaced bands. Working in the log domain makes onset strength
/// independent of playback volume, and giving each band equal weight keeps a
/// kick drum visible against a wall of cymbals.
///
/// Onsets are not beats. They are fed to `BeatTracker`, which estimates tempo
/// and beat phase; while a tempo is locked, `beatCount` advances on the
/// predicted grid instead of on every transient.
final class MusicFeatureAnalyzer {
    var sourceDescription: String
    /// Receives every hop's beat-map features (time is stream time) and the
    /// hop's host time. Called on whatever queue is analysing.
    var hopObserver: ((HopFeature, TimeInterval) -> Void)?

    private static let windowSize = 2_048
    private static let hopSize = 512
    private static let logCompression = 1_000.0
    /// Floor for the onset auto-gain. Real onsets measure roughly 0.1…0.8 in
    /// these units while a steady tone leaves numerical ripple around 1e-4, so
    /// a floor two orders of magnitude above the ripple keeps a decaying gain
    /// from amplifying a held note back up into phantom onsets, and still lets
    /// genuinely quiet material drive a full show.
    private static let minimumOnsetScale = 0.01

    private struct BinRange {
        let first: Int
        let last: Int
        var count: Int { max(1, last - first + 1) }
    }

    /// The presentation spectrum groups bins independently of sample rate.
    /// Precompute the inverse of `(bin - 1) * 32 / usable` once, preserving
    /// those exact bucket boundaries without dividing for every FFT bin.
    private static let spectrumRanges: [BinRange] = {
        let usable = windowSize / 2 - 1
        return (0..<32).map { bucket in
            BinRange(first: 1 + (bucket * usable + 31) / 32,
                     last: ((bucket + 1) * usable + 31) / 32)
        }
    }()

    // Gapless STFT plumbing.
    private var channelRings: [[Float]] = []
    private var ringWriteIndex = 0
    private var samplesUntilHop = MusicFeatureAnalyzer.hopSize
    /// Hops left before the ring holds a whole window again. Until then each
    /// hop compares a partly empty window with an emptier one, which reads as
    /// a full-strength onset (and a flash, when flashes are allowed) and then
    /// inflates the onset gain for seconds. Level and bands are still measured.
    private var warmupHopsRemaining = MusicFeatureAnalyzer.windowSize / MusicFeatureAnalyzer.hopSize
    private var processedSamples: Int64 = 0
    private var chronologicalSamples = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize)
    private var windowedSamples = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize)
    private var hannWindow = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize)

    // One reusable Accelerate real FFT.
    private var fftSetup: FFTSetup?
    private var fftLog2Size: vDSP_Length = 0
    private var fftReal = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var fftImaginary = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var fftMagnitudes = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var spectrumPower = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var magnitudeScratch = [Float](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var logMagnitudes = [Double](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)
    private var previousLogMagnitudes = [Double](repeating: 0, count: MusicFeatureAnalyzer.windowSize / 2)

    // Band layout, rebuilt when the capture format changes.
    private var configuredSampleRate: Double = 0
    // Every completed hop has the same duration until the format changes.
    // Fixed envelope coefficients do not need new exponentials per hop.
    private var hopInterval: Double = 0
    private var bandPeakDecay: Double = 1
    private var onsetScaleDecay: Double = 1
    private var noveltyCoefficient: Double = 0
    private var energyCoefficient: Double = 0
    private var dropDecay: Double = 1
    private var fallbackPulseDecay: Double = 1
    private var transientHopDecay: Double = 1
    private var bassBins = BinRange(first: 1, last: 1)
    private var midsBins = BinRange(first: 1, last: 1)
    private var highsBins = BinRange(first: 1, last: 1)
    private var kickBins = BinRange(first: 1, last: 1)
    private var snareBins = BinRange(first: 1, last: 1)
    private var hatBins = BinRange(first: 1, last: 1)
    private var fluxBands: [BinRange] = []
    private var chromaBins: [[Int]] = Array(repeating: [], count: 12)

    // Automatic gain. Everything the show reacts to is normalized against a
    // fast-attack / slow-decay peak so the choreography looks the same whether
    // the music is quiet or cranked.
    private var bandPeak: Double = 0.0005
    private var odfScale = MusicFeatureAnalyzer.minimumOnsetScale
    private var kickScale = MusicFeatureAnalyzer.minimumOnsetScale
    private var snareScale = MusicFeatureAnalyzer.minimumOnsetScale
    private var hatScale = MusicFeatureAnalyzer.minimumOnsetScale

    // Show envelopes and onset gating.
    private var noveltyBaseline: Double = 0
    private var noveltyDeviation: Double = 0
    private var beatCooldownRemaining: Double = 0
    private var pulseEnv: Double = 0
    private var dropEnv: Double = 0
    private var energyBaseline: Double = 0
    private var beatCount = 0
    private var previousEnergy: Double = 0
    private var lastStereo: Double = 0.5

    // Beat tracking runs on the analyzer's own sample clock — immune to
    // callback jitter — and is converted to host time for renderers through a
    // slowly-corrected anchor.
    private let beatTracker = BeatTracker()
    private var hostTimeOffset: TimeInterval = 0
    private var hasHostAnchor = false
    private var lastBufferEnd: TimeInterval?

    init(sourceDescription: String) {
        self.sourceDescription = sourceDescription
        vDSP_hann_window(&hannWindow, vDSP_Length(Self.windowSize), Int32(vDSP_HANN_DENORM))
        fftLog2Size = vDSP_Length(round(log2(Double(Self.windowSize))))
        fftSetup = vDSP_create_fftsetup(fftLog2Size, FFTRadix(kFFTRadix2))
    }

    deinit {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
    }

    /// Consumes one capture buffer and returns the most recent hop's features,
    /// or nil when the buffer did not complete a hop.
    ///
    /// - Parameter hostTime: When the buffer was captured, on the same clock
    ///   the renderer uses. Beat times are reported on that clock.
    func analyze(_ buffer: AVAudioPCMBuffer, hostTime: TimeInterval? = nil) -> AudioReactiveSnapshot? {
        guard !buffer.format.isInterleaved, let channelData = buffer.floatChannelData, fftSetup != nil else { return nil }
        let frameCount = Int(buffer.frameLength)
        let sampleRate = buffer.format.sampleRate
        let channels = Int(buffer.format.channelCount)
        guard frameCount > 0, sampleRate > 0, channels > 0 else { return nil }
        if channelRings.count != channels {
            resetStream()
            channelRings = Array(repeating: Array(repeating: 0, count: Self.windowSize), count: channels)
        }
        if configuredSampleRate != 0 && configuredSampleRate != sampleRate { resetStream() }
        // Accurate sample timestamps expose missing or duplicate audio. Never
        // splice a discontinuity into the FFT as if it were a musical onset.
        if let hostTime, let last = lastBufferEnd {
            if hostTime <= last { return nil }
            if abs(hostTime - last - Double(frameCount) / sampleRate) > 0.03 { resetStream() }
        }
        lastBufferEnd = hostTime
        configureIfNeeded(sampleRate: sampleRate)

        if channels >= 2 {
            var leftMean: Float = 0
            var rightMean: Float = 0
            vDSP_measqv(channelData[0], 1, &leftMean, vDSP_Length(frameCount))
            vDSP_measqv(channelData[1], 1, &rightMean, vDSP_Length(frameCount))
            let left = Double(sqrt(leftMean))
            let right = Double(sqrt(rightMean))
            lastStereo = (left + right) < 1e-8 ? 0.5 : right / (left + right)
        } else {
            lastStereo = 0.5
        }

        updateHostAnchor(
            hostTime: hostTime ?? ProcessInfo.processInfo.systemUptime,
            streamTime: Double(processedSamples + Int64(frameCount)) / sampleRate
        )

        var latest: AudioReactiveSnapshot?
        var strongestBeat = 0.0
        var strongestKick = 0.0
        var strongestSnare = 0.0
        var strongestPercussion = 0.0
        var strongestOnset = 0.0
        var index = 0
        while index < frameCount {
            let chunk = max(1, min(samplesUntilHop, frameCount - index))
            copyIntoRing(channelData, from: index, count: chunk)
            index += chunk
            processedSamples += Int64(chunk)
            samplesUntilHop -= chunk
            if samplesUntilHop <= 0 {
                samplesUntilHop = Self.hopSize
                let snapshot = analyzeHop(sampleRate: sampleRate)
                if let hopObserver {
                    // The same onset mix the beat tracker consumes.
                    let feature = HopFeature(
                        time: Double(processedSamples) / sampleRate,
                        onset: clamp(snapshot.onset * 0.6 + snapshot.kick * 0.4),
                        kick: snapshot.kick,
                        energy: snapshot.energy
                    )
                    hopObserver(feature, snapshot.analysisTimestamp ?? feature.time)
                }
                // Earlier hits remain audible evidence, but must already have
                // aged when published at the final hop's analysis timestamp.
                strongestBeat = max(strongestBeat * transientHopDecay, snapshot.beat)
                strongestKick = max(strongestKick * transientHopDecay, snapshot.kick)
                strongestSnare = max(strongestSnare * transientHopDecay, snapshot.snare)
                strongestPercussion = max(strongestPercussion * transientHopDecay, snapshot.percussion)
                strongestOnset = max(strongestOnset * transientHopDecay, snapshot.onset)
                latest = snapshot
            }
        }
        guard var snapshot = latest else { return nil }
        snapshot.inputChannels = channels
        // A transient can land on any hop in the buffer, not only the last.
        // Keep each channel's strongest aged hit. Pulse and drop already carry
        // their own continuous envelopes through every hop.
        snapshot.beat = strongestBeat
        snapshot.kick = strongestKick
        snapshot.snare = strongestSnare
        snapshot.percussion = strongestPercussion
        snapshot.onset = strongestOnset
        // Only the final hop is returned. Keep onset/tempo processing at the
        // full hop rate, but build presentation vectors once per buffer.
        snapshot.chroma = chromaVector()
        snapshot.spectrum = spectrumVector()
        return snapshot
    }

    // MARK: - Per-hop analysis

    private func analyzeHop(sampleRate: Double) -> AudioReactiveSnapshot {
        let dt = hopInterval
        let streamTime = Double(processedSamples) / sampleRate

        // Average channel POWER, not waveforms. Stereo widening and opposite
        // phase are audible but can vanish in an (L + R) / 2 downmix. This also
        // preserves hard-panned instruments without inventing extra frequencies.
        let binCount = vDSP_Length(fftMagnitudes.count)
        var totalMeanSquare: Float = 0
        let channelCount = Float(max(1, channelRings.count))
        if channelRings.count <= 1 {
            // A zero window still advances onset/tempo state, but needs no FFT.
            fillChronologicalWindow(channel: 0)
            vDSP_measqv(chronologicalSamples, 1, &totalMeanSquare, vDSP_Length(Self.windowSize))
            if totalMeanSquare > 0 {
                vDSP_vmul(chronologicalSamples, 1, hannWindow, 1, &windowedSamples, 1,
                          vDSP_Length(Self.windowSize))
                updateSpectrumPower()
                // Separate buffers satisfy Swift's mutable-access rules.
                var sqrtCount = Int32(fftMagnitudes.count)
                vvsqrtf(&magnitudeScratch, &fftMagnitudes, &sqrtCount)
                swap(&fftMagnitudes, &magnitudeScratch)
            } else {
                vDSP_vclr(&fftMagnitudes, 1, binCount)
            }
        } else {
            vDSP_vclr(&spectrumPower, 1, binCount)
            for channel in channelRings.indices {
                fillChronologicalWindow(channel: channel)
                var meanSquare: Float = 0
                vDSP_measqv(chronologicalSamples, 1, &meanSquare, vDSP_Length(Self.windowSize))
                totalMeanSquare += meanSquare
                guard meanSquare > 0 else { continue }
                vDSP_vmul(chronologicalSamples, 1, hannWindow, 1, &windowedSamples, 1,
                          vDSP_Length(Self.windowSize))
                updateSpectrumPower()
                // Stay in power until channels are combined: computing each
                // channel's square root only to square it again is redundant.
                vDSP_vadd(spectrumPower, 1, fftMagnitudes, 1, &spectrumPower, 1, binCount)
            }
            var invChannels = 1 / channelCount
            // Separate buffers: Swift exclusivity rejects in-place vvsqrtf.
            vDSP_vsmul(spectrumPower, 1, &invChannels, &magnitudeScratch, 1, binCount)
            var sqrtCount = Int32(fftMagnitudes.count)
            vvsqrtf(&fftMagnitudes, &magnitudeScratch, &sqrtCount)
        }
        let rms = Double(sqrt(totalMeanSquare / channelCount))
        // Compressed log magnitudes are what the flux is measured on: the
        // difference of two logs is a ratio, so an onset means the same thing
        // at any playback volume. spectrumPower is free here and avoids an
        // overlapping in-place vvlog1pf on magnitudeScratch.
        var compression = Float(Self.logCompression)
        vDSP_vsmul(fftMagnitudes, 1, &compression, &magnitudeScratch, 1, binCount)
        var n = Int32(fftMagnitudes.count)
        vvlog1pf(&spectrumPower, &magnitudeScratch, &n)
        vDSP_vspdp(spectrumPower, 1, &logMagnitudes, 1, binCount)

        // Fixed soft-knee loudness preserves quiet/loud contrast. Adaptive gain
        // remains in the onset detector, where playback-volume independence is useful.
        let level = clamp(log1p(max(0, rms - 0.001) * 20) / log1p(10))

        let bassRaw = bandMagnitude(bassBins)
        let midsRaw = bandMagnitude(midsBins)
        let highsRaw = bandMagnitude(highsBins)
        let loudestBand = max(bassRaw, max(midsRaw, highsRaw))
        bandPeak = loudestBand > bandPeak
            ? bandPeak + (loudestBand - bandPeak) * 0.3
            : max(0.000_02, bandPeak * bandPeakDecay)
        let bandScale = 0.9 / bandPeak * sqrt(level)
        let bass = clamp(bassRaw * bandScale)
        let mids = clamp(midsRaw * bandScale)
        let highs = clamp(highsRaw * bandScale)

        // Onsets: rectified flux of log magnitudes. Each log-spaced band is
        // averaged and then weighted equally, so a kick occupying three bins
        // counts as much as cymbals spread over hundreds.
        var rawOnset = 0.0, rawKick = 0.0, rawSnare = 0.0, rawHat = 0.0
        if warmupHopsRemaining > 0 {
            warmupHopsRemaining -= 1
        } else {
            var bandFluxTotal = 0.0
            for band in fluxBands { bandFluxTotal += positiveFlux(band) }
            rawOnset = fluxBands.isEmpty ? 0 : bandFluxTotal / Double(fluxBands.count)
            rawKick = positiveFlux(kickBins)
            rawSnare = positiveFlux(snareBins)
            rawHat = positiveFlux(hatBins)
        }
        swap(&logMagnitudes, &previousLogMagnitudes)

        let onset = normalize(rawOnset, scale: &odfScale)
        let kick = normalize(rawKick, scale: &kickScale)
        let snare = normalize(rawSnare, scale: &snareScale)
        let percussion = normalize(rawHat, scale: &hatScale)
        let energy = clamp(level * 0.4 + bass * 0.3 + mids * 0.16 + highs * 0.14)

        // Tempo and phase. The tracker runs on stream time so it is unaffected
        // by callback jitter; its grid is converted to host time below.
        //
        // The onset function it sees leans on the low band, because that is
        // where the beat usually lives. On the equally-weighted broadband
        // function alone, sixteenth-note hi-hats correlate just as strongly at
        // 160 BPM as the kick pattern does at 120, and the search can settle on
        // the hats. Mixing in the kick band breaks that tie toward the pulse a
        // listener would clap to, while the broadband term still carries
        // material with no kick at all.
        let beatOnset = clamp(onset * 0.6 + kick * 0.4)
        let emittedBeats = beatTracker.process(
            onset: beatOnset,
            lowFrequencyOnset: kick,
            at: streamTime
        )
        let grid = beatTracker.grid

        // Adaptive onset gate on the same signal. Only used as a fallback:
        // material without a detectable pulse (ambient, spoken word, sparse
        // acoustic) still gets a show, it is just driven by onsets rather than
        // by a grid.
        noveltyBaseline += (beatOnset - noveltyBaseline) * noveltyCoefficient
        noveltyDeviation += (abs(beatOnset - noveltyBaseline) - noveltyDeviation) * noveltyCoefficient
        let onsetThreshold = noveltyBaseline + max(0.09, noveltyDeviation * 2.2)

        var beatStrength = 0.0
        if grid.isLocked {
            if emittedBeats > 0 {
                beatCount += emittedBeats
                beatStrength = clamp(0.6 + onset * 0.4)
            }
        } else if beatOnset > onsetThreshold, beatOnset > 0.18, beatCooldownRemaining <= 0 {
            beatCount += 1
            beatCooldownRemaining = 0.16
            beatStrength = clamp(0.5 + beatOnset * 0.5)
        }
        beatCooldownRemaining = max(0, beatCooldownRemaining - dt)

        // Pulse decays over a fraction of the beat, so it reads as one discrete
        // hit per beat at any tempo instead of a fixed twitch rate.
        let pulseDecay = grid.isLocked ? min(0.34, max(0.1, grid.interval * 0.42)) : 0.16
        let pulseCoefficient = grid.isLocked ? exp(-dt / pulseDecay) : fallbackPulseDecay
        pulseEnv = max(pulseEnv * pulseCoefficient, onset * 0.85)
        if beatStrength > 0 { pulseEnv = max(pulseEnv, 0.9) }
        let pulse = clamp(pulseEnv)

        // Sustained energy above the running baseline. Music Mode treats this
        // as evidence, not as guaranteed section/drop detection.
        energyBaseline += (energy - energyBaseline) * energyCoefficient
        let intensity = clamp((energy - 0.5) * 2.4) * clamp((energy - energyBaseline) * 4 + 0.3)
        dropEnv = max(dropEnv * dropDecay, intensity)

        // Mood: treble-leaning reads bright/airy (→1), bass-leaning dark/heavy (→0).
        let mood = clamp(0.5 + (highs - bass) * 0.6 + mids * 0.05)
        let slope = energy - previousEnergy
        previousEnergy = energy
        let metre = max(1, grid.metre)
        let feelMultiplier = grid.timeFeel.intervalMultiplier
        let feltInterval = grid.isLocked ? grid.interval * feelMultiplier : 0
        let feltTempo = grid.isLocked && feelMultiplier > 0 ? grid.tempo / feelMultiplier : 0

        return AudioReactiveSnapshot(
            level: level,
            beat: beatStrength,
            kick: kick,
            snare: snare,
            percussion: percussion,
            bass: bass,
            mids: mids,
            highs: highs,
            energy: energy,
            mood: mood,
            confidence: clamp(level * 1.8),
            pulse: pulse,
            drop: clamp(dropEnv),
            beatCount: beatCount,
            tempo: grid.isLocked ? grid.tempo : 0,
            beatInterval: grid.isLocked ? grid.interval : 0,
            beatConfidence: grid.confidence,
            beatReferenceTime: grid.lastBeatTime > 0 ? grid.lastBeatTime + hostTimeOffset : 0,
            beatInBar: snapshotBeatInBar(grid),
            isTempoLocked: grid.isLocked,
            metre: metre,
            metreConfidence: grid.metreConfidence,
            timeFeel: grid.timeFeel,
            feltInterval: feltInterval,
            feltTempo: feltTempo,
            stereo: lastStereo,
            chroma: [],
            spectrum: [],
            phrasePosition: (beatCount / metre) % 8,
            energySlope: slope,
            sourceDescription: sourceDescription,
            analysisTimestamp: streamTime + hostTimeOffset,
            rawRMS: rms,
            onset: onset,
            gridBeatPosition: grid.beatCount,
            analyzedSamples: processedSamples
        )
    }

    // MARK: - Spectrum

    /// Leaves scaled squared magnitudes in `fftMagnitudes`; the caller takes
    /// one square root after averaging all audible channels' power.
    private func updateSpectrumPower() {
        guard let fftSetup else { return }
        let size = Self.windowSize
        let half = size / 2
        fftReal.withUnsafeMutableBufferPointer { real in
            fftImaginary.withUnsafeMutableBufferPointer { imaginary in
                guard let realBase = real.baseAddress, let imaginaryBase = imaginary.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imaginaryBase)
                // A real FFT packs consecutive even/odd samples into the two
                // split arrays. vDSP_ctoz expresses that exact permutation.
                windowedSamples.withUnsafeBufferPointer { samples in
                    guard let base = samples.baseAddress else { return }
                    base.withMemoryRebound(to: DSPComplex.self, capacity: half) { interleaved in
                        vDSP_ctoz(interleaved, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, fftLog2Size, FFTDirection(FFT_FORWARD))
                fftMagnitudes.withUnsafeMutableBufferPointer { magnitudes in
                    guard let magnitudeBase = magnitudes.baseAddress else { return }
                    vDSP_zvmags(&split, 1, magnitudeBase, 1, vDSP_Length(half))
                }
            }
        }
        var scale = 1 / Float(size * size)
        vDSP_vsmul(fftMagnitudes, 1, &scale, &fftMagnitudes, 1, vDSP_Length(half))
        // Bin 0 packs DC and Nyquist together and carries rumble and any DC
        // offset, so it never participates in a band.
    }

    private func bandMagnitude(_ range: BinRange) -> Double {
        var mean: Float = 0
        fftMagnitudes.withUnsafeBufferPointer { magnitudes in
            guard let base = magnitudes.baseAddress else { return }
            vDSP_meanv(base.advanced(by: range.first), 1, &mean, vDSP_Length(range.count))
        }
        return Double(mean)
    }

    private func positiveFlux(_ range: BinRange) -> Double {
        var total = 0.0
        for index in range.first...range.last {
            let difference = logMagnitudes[index] - previousLogMagnitudes[index]
            if difference > 0 { total += difference }
        }
        return total / Double(range.count)
    }

    private func spectrumVector() -> [Double] {
        var bins = [Double](repeating: 0, count: 32)
        var peak = 0.0
        fftMagnitudes.withUnsafeBufferPointer { magnitudes in
            guard let base = magnitudes.baseAddress else { return }
            for (index, range) in Self.spectrumRanges.enumerated() {
                var maximum: Float = 0
                vDSP_maxv(base.advanced(by: range.first), 1, &maximum, vDSP_Length(range.count))
                bins[index] = Double(maximum)
                peak = max(peak, bins[index])
            }
        }
        guard peak > 1e-9 else { return bins }
        for index in bins.indices { bins[index] = min(1, bins[index] / peak) }
        return bins
    }

    private func chromaVector() -> [Double] {
        var bins = [Double](repeating: 0, count: 12)
        for pitchClass in chromaBins.indices {
            for index in chromaBins[pitchClass] {
                bins[pitchClass] += Double(fftMagnitudes[index])
            }
        }
        let peak = bins.max() ?? 0
        guard peak > 1e-9 else { return bins }
        for index in bins.indices { bins[index] = min(1, bins[index] / peak) }
        return bins
    }

    /// Divides by a fast-attack, slow-decay peak so onset strength is relative
    /// to how hard this material actually hits, not to absolute volume.
    private func normalize(_ value: Double, scale: inout Double) -> Double {
        if value > scale {
            scale += (value - scale) * 0.3
        } else {
            scale = max(Self.minimumOnsetScale, scale * onsetScaleDecay)
        }
        return clamp(value / scale * 0.9)
    }

    // MARK: - Buffering

    private func copyIntoRing(_ channels: UnsafePointer<UnsafeMutablePointer<Float>>, from sourceIndex: Int, count: Int) {
        var copied = 0
        while copied < count {
            let amount = min(Self.windowSize - ringWriteIndex, count - copied)
            let destinationIndex = ringWriteIndex
            let sourceOffset = sourceIndex + copied
            for channel in channelRings.indices {
                channelRings[channel].withUnsafeMutableBufferPointer { destination in
                    guard let destinationBase = destination.baseAddress else { return }
                    destinationBase.advanced(by: destinationIndex)
                        .update(from: channels[channel].advanced(by: sourceOffset), count: amount)
                }
            }
            ringWriteIndex = (ringWriteIndex + amount) % Self.windowSize
            copied += amount
        }
    }

    /// Unrolls the ring into oldest-to-newest order. `ringWriteIndex` is the
    /// next slot to write, which is also the oldest retained sample.
    private func fillChronologicalWindow(channel: Int) {
        let size = Self.windowSize
        let head = ringWriteIndex
        let tail = size - head
        chronologicalSamples.withUnsafeMutableBufferPointer { destination in
            channelRings[channel].withUnsafeBufferPointer { source in
                guard let destinationBase = destination.baseAddress,
                      let sourceBase = source.baseAddress else { return }
                destinationBase.update(from: sourceBase.advanced(by: head), count: tail)
                if head > 0 {
                    destinationBase.advanced(by: tail).update(from: sourceBase, count: head)
                }
            }
        }
    }

    /// Reacquire after missing audio or a format change; old spectral windows,
    /// tempo history and sample-rate arithmetic cannot cross that boundary.
    func resetStream() {
        channelRings = Array(repeating: Array(repeating: 0, count: Self.windowSize), count: channelRings.count)
        ringWriteIndex = 0; samplesUntilHop = Self.hopSize; processedSamples = 0
        warmupHopsRemaining = Self.windowSize / Self.hopSize
        previousLogMagnitudes = Array(repeating: 0, count: Self.windowSize / 2)
        logMagnitudes = previousLogMagnitudes
        beatTracker.reset()
        hostTimeOffset = 0; hasHostAnchor = false; lastBufferEnd = nil
        bandPeak = 0.0005
        odfScale = Self.minimumOnsetScale; kickScale = Self.minimumOnsetScale
        snareScale = Self.minimumOnsetScale; hatScale = Self.minimumOnsetScale
        noveltyBaseline = 0; noveltyDeviation = 0; beatCooldownRemaining = 0
        pulseEnv = 0; dropEnv = 0; energyBaseline = 0; previousEnergy = 0
    }

    private func configureIfNeeded(sampleRate: Double) {
        guard sampleRate != configuredSampleRate else { return }
        configuredSampleRate = sampleRate
        hopInterval = Double(Self.hopSize) / sampleRate
        bandPeakDecay = exp(-hopInterval / 8)
        onsetScaleDecay = exp(-hopInterval / 6)
        noveltyCoefficient = 1 - exp(-hopInterval / 1.5)
        energyCoefficient = 1 - exp(-hopInterval / 3.3)
        dropDecay = exp(-hopInterval / 0.3)
        fallbackPulseDecay = exp(-hopInterval / 0.16)
        transientHopDecay = exp(-hopInterval / 0.08)
        bassBins = binRange(low: 45, high: 160, sampleRate: sampleRate)
        midsBins = binRange(low: 350, high: 2_200, sampleRate: sampleRate)
        highsBins = binRange(low: 3_200, high: 12_000, sampleRate: sampleRate)
        kickBins = binRange(low: 40, high: 150, sampleRate: sampleRate)
        snareBins = binRange(low: 200, high: 2_000, sampleRate: sampleRate)
        hatBins = binRange(low: 3_000, high: 12_000, sampleRate: sampleRate)
        fluxBands = makeFluxBands(sampleRate: sampleRate)
        // Pitch classes depend on the capture format, not the audio. Avoid
        // recalculating logarithms and rounding hundreds of bins every hop.
        chromaBins = Array(repeating: [], count: 12)
        for index in 1..<Self.windowSize / 2 {
            let frequency = Double(index) * sampleRate / Double(Self.windowSize)
            guard frequency >= 40, frequency <= 5_000 else { continue }
            let midi = 69 + 12 * log2(frequency / 440)
            let pitchClass = ((Int(midi.rounded()) % 12) + 12) % 12
            chromaBins[pitchClass].append(index)
        }
        beatTracker.configure(frameInterval: hopInterval)
    }

    private func binRange(low: Double, high: Double, sampleRate: Double) -> BinRange {
        let maximumBin = Self.windowSize / 2 - 1
        let first = min(maximumBin, max(1, Int(ceil(low * Double(Self.windowSize) / sampleRate))))
        let last = min(maximumBin, max(first, Int(floor(high * Double(Self.windowSize) / sampleRate))))
        return BinRange(first: first, last: last)
    }

    /// Log-spaced bands for the onset function. Bands that collapse onto the
    /// same bins at the bottom of the spectrum are merged, so the lowest bins
    /// are not counted several times over.
    private func makeFluxBands(sampleRate: Double) -> [BinRange] {
        let bandCount = 24
        let lowest = 40.0
        let highest = min(16_000, sampleRate / 2 - 1)
        guard highest > lowest else { return [] }
        let ratio = pow(highest / lowest, 1 / Double(bandCount))
        var bands: [BinRange] = []
        bands.reserveCapacity(bandCount)
        var lower = lowest
        for _ in 0..<bandCount {
            let upper = lower * ratio
            let range = binRange(low: lower, high: upper, sampleRate: sampleRate)
            if let previous = bands.last, previous.first == range.first, previous.last == range.last {
                lower = upper
                continue
            }
            bands.append(range)
            lower = upper
        }
        return bands
    }

    /// Keeps the analyzer's sample clock aligned with the renderer's clock
    /// without inheriting per-callback jitter.
    private func updateHostAnchor(hostTime: TimeInterval, streamTime: TimeInterval) {
        let target = hostTime - streamTime
        if !hasHostAnchor {
            hostTimeOffset = target
            hasHostAnchor = true
        } else {
            hostTimeOffset += (target - hostTimeOffset) * 0.05
        }
    }

    private func clamp(_ value: Double) -> Double { max(0, min(1, value)) }

    /// Remap the bar position onto the detected metre for choreography without
    /// rewriting `BeatGrid.beatInBar`, which the four-four downbeat tests read.
    private func snapshotBeatInBar(_ grid: BeatGrid) -> Int {
        if grid.metre != BeatTracker.beatsPerBar, grid.metre > 0 {
            return ((grid.beatCount % grid.metre) + grid.metre) % grid.metre
        }
        return grid.beatInBar
    }
}

#if os(macOS)
/// Result of attempting to start ScreenCaptureKit system-audio capture.
enum SystemAudioStartResult {
    case started
    case needsScreenRecording   // Screen Recording not granted (macOS prompts on the first-ever ask)
    case unavailable            // OS too old / no display / capture error
}

protocol SystemAudioCapturing: AnyObject {
    var onFailure: (() -> Void)? { get set }
    func start(completion: @escaping (SystemAudioStartResult) -> Void)
    func stop()
}

final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, SystemAudioCapturing {
    var onFailure: (() -> Void)?
    private var stream: SCStream?
    private var startTask: Task<Void, Never>?
    private let onBuffer: (AVAudioPCMBuffer, TimeInterval) -> Void

    init(onBuffer: @escaping (AVAudioPCMBuffer, TimeInterval) -> Void) { self.onBuffer = onBuffer }

    func start(completion: @escaping (SystemAudioStartResult) -> Void) {
        guard #available(macOS 13.0, *) else { completion(.unavailable); return }

        // Screen Recording's system sheet may offer to quit and reopen the
        // requesting app. Refresh this exact bundle before asking so Launch
        // Services does not choose a stale DerivedData/test copy that happens
        // to share LumenDesk's bundle identifier.
        _ = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)

        startTask = Task { @MainActor in
            do {
                // Ask ScreenCaptureKit itself whether capture is allowed instead
                // of pre-gating on CGPreflightScreenCaptureAccess(): the preflight
                // only reflects the TCC state from process launch, so it kept
                // answering "denied" after the user granted Screen Recording and
                // Music Mode never noticed the grant. SCShareableContent consults
                // the live TCC state on every call — and shows the system
                // permission prompt on the first-ever request — so each start
                // sees the user's current answer.
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled else { return }
                guard let display = content.displays.first else {
                    completion(.unavailable)
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.capturesAudio = true
                configuration.excludesCurrentProcessAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                // Minimal, throttled video path (SCK requires a display filter
                // even for audio-only capture).
                configuration.width = 2
                configuration.height = 2
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                configuration.queueDepth = 3
                configuration.showsCursor = false
                let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "LumenDesk.systemAudio", qos: .userInitiated))
                // A display stream always produces video frames. Register a
                // (no-op) screen output too — the delegate ignores non-audio —
                // so the frames are consumed instead of spamming "stream output
                // NOT found / Dropping frame" and churning CPU on the capture
                // pipeline and the log flood.
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "LumenDesk.systemVideo"))
                try await stream.startCapture()
                guard !Task.isCancelled else {
                    try? await stream.stopCapture()
                    return
                }
                self.stream = stream
                self.startTask = nil
                completion(.started)
            } catch {
                guard !Task.isCancelled else { return }
                self.startTask = nil
                // ScreenCaptureKit surfaces a missing Screen Recording grant as
                // .userDeclined; anything else is a genuine capture failure.
                let denied = (error as? SCStreamError)?.code == .userDeclined
                completion(denied ? .needsScreenRecording : .unavailable)
            }
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        guard let stream else { return }
        Task { try? await stream.stopCapture() }
        self.stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let buffer = try? sampleBuffer.asOwnedPCMBuffer() else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let end = pts + Double(buffer.frameLength) / buffer.format.sampleRate
        onBuffer(buffer, end.isFinite ? end : ProcessInfo.processInfo.systemUptime)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            self.onFailure?()
        }
    }
}

private extension CMSampleBuffer {
    /// Preserve planar channels (including stereo) in owned Float32 storage.
    /// Reject unsupported formats explicitly rather than interpreting integers as floats.
    func asOwnedPCMBuffer() throws -> AVAudioPCMBuffer? {
        guard let asbd = formatDescription?.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32 else { return nil }
        let frames = AVAudioFrameCount(numSamples)
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame, interleaved: false) else { return nil }
        return try withAudioBufferList { abl, _ -> AVAudioPCMBuffer? in
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let dst = out.floatChannelData else { return nil }
            out.frameLength = frames
            var channel = 0
            for ab in abl {
                let count = Int(ab.mNumberChannels)
                guard count > 0, let data = ab.mData,
                      channel + count <= Int(asbd.mChannelsPerFrame),
                      Int(ab.mDataByteSize) >= Int(frames) * count * MemoryLayout<Float>.size else { return nil }
                let src = data.assumingMemoryBound(to: Float.self)
                if count == 1 {
                    dst[channel].update(from: src, count: Int(frames))
                    channel += 1
                    continue
                }
                for c in 0..<count {
                    for i in 0..<Int(frames) { dst[channel + c][i] = src[i * count + c] }
                }
                channel += count
            }
            return channel == Int(asbd.mChannelsPerFrame) ? out : nil
        }
    }
}
#endif
