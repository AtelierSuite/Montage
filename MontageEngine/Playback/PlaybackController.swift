import AVFoundation
import Observation

/// Plays a project in the editor's preview, and follows its edits.
///
/// Wraps an `AVPlayer` whose item plays a `BuiltComposition` of the project.
/// When the project changes in a way that changes what plays, the composition
/// is built again off the main actor, a moment after the last change so a
/// drag doesn't rebuild on every step, and swapped in as a new player item at
/// the same time, still playing if it was. Every change goes straight into
/// `snapshot`, where whatever renders reads parameters that don't need a
/// rebuild.
///
/// One per open project. Call `invalidate()` when the project closes.
@MainActor
@Observable
public final class PlaybackController {
    /// The player to show in a player layer.
    public let player = AVPlayer()
    /// The project as of its latest edit, for the compositor and audio taps.
    public let snapshot: ProjectSnapshot

    /// The project as last handed in.
    public private(set) var project: Project
    /// What's playing: the composition built from the project, or nil before
    /// the first build is done.
    public private(set) var composition: BuiltComposition?
    /// Whether a build is waiting or running.
    public private(set) var isBuilding = false

    /// Where the playhead is.
    public private(set) var currentTime = CMTime.zero
    /// Whether playback is running, or is to run once a seek or rebuild is done.
    public private(set) var isPlaying = false
    /// How fast playback runs while it does: 1 forwards, faster when
    /// shuttled, and below zero backwards.
    public private(set) var rate: Float = 1
    /// Whether the playhead is being dragged.
    public private(set) var isScrubbing = false
    /// The stretch being played on its own, if one is: playback stops at its
    /// end, or with `loopsRange`, goes back to its start.
    public private(set) var playRange: CMTimeRange?
    public private(set) var loopsRange = false
    /// Why the player couldn't play the composition, if it couldn't. Cleared
    /// when the next one is swapped in.
    public private(set) var playbackError: (any Error)?

    /// Whether large video plays from its proxy where one has been made.
    /// Changing it builds the composition again.
    public var usesProxies = false {
        didSet {
            if usesProxies != oldValue { scheduleRebuild(after: .zero) }
        }
    }

    /// How long the timeline runs.
    public var duration: CMTime { project.duration }
    /// The project's frame grid.
    public var frames: FrameTime { FrameTime(frameDuration: project.settings.frameDuration) }
    /// Whether there's anything to play.
    public var hasContent: Bool { !project.tracks.allSatisfy(\.clips.isEmpty) }

    @ObservationIgnored private var mediaResolver: MediaResolver
    /// Media the last build opened, for the next to use again.
    @ObservationIgnored private let mediaCache = MediaCache()
    /// How long after the last change a rebuild waits.
    @ObservationIgnored private let rebuildDelay: Duration
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var timeObserverInterval = CMTime.invalid
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var isInvalidated = false

    // Seeks are chased rather than queued: while one is under way, only the
    // latest time asked for is kept, and sought once it's done. Dragging the
    // playhead asks for many more times than the player can show.
    @ObservationIgnored private var pendingSeek: (time: CMTime, tolerance: CMTime)?
    @ObservationIgnored private var seekInFlight: Int?
    @ObservationIgnored private var seekCount = 0

    /// How far a seek may land from its time while the playhead is dragged,
    /// so the player can show the nearest frame it has rather than decode the
    /// exact one. Letting go seeks exactly.
    private static let scrubTolerance = CMTime(value: 1, timescale: 10)

    public init(project: Project, mediaResolver: MediaResolver, rebuildDelay: Duration = .milliseconds(150)) {
        self.project = project
        self.mediaResolver = mediaResolver
        self.rebuildDelay = rebuildDelay
        snapshot = ProjectSnapshot(project)
        player.actionAtItemEnd = .pause
        // Media is local, so there's no network to wait to buffer from.
        player.automaticallyWaitsToMinimizeStalling = false
        scheduleRebuild(after: .zero)
    }

    isolated deinit {
        tearDown()
    }

    /// Stops playback and lets go of the player's item. The controller
    /// does nothing more afterwards.
    public func invalidate() {
        tearDown()
    }

    // MARK: - Following edits

    /// Hands in the project after an edit. The snapshot takes it at once; the
    /// composition is rebuilt shortly unless the edit can't change it.
    public func update(project: Project, mediaResolver: MediaResolver) {
        snapshot.update(project)
        let previous = self.project
        self.project = project
        self.mediaResolver = mediaResolver
        // A resolver can't be compared, so a changed one always rebuilds:
        // the media it finds may be different.
        if Self.needsRebuild(from: previous, to: project) {
            scheduleRebuild(after: rebuildDelay)
        } else if previous != project, !isPlaying {
            // The compositor draws the edit from the snapshot, but a paused
            // player only draws again when asked to.
            redrawPausedFrame()
        }
        if currentTime > duration { seek(to: duration) }
    }

    /// Draws the paused frame again, with the latest edit. Seeking to where
    /// the player already is draws nothing new; handing the item its video
    /// composition afresh does, without moving the playhead.
    private func redrawPausedFrame() {
        guard let item = player.currentItem, let videoComposition = item.videoComposition else { return }
        item.videoComposition = AVVideoComposition(configuration: AVVideoComposition.Configuration(videoComposition: videoComposition))
    }

    /// Hands in a new resolver, such as when the project has moved.
    public func update(mediaResolver: MediaResolver) {
        self.mediaResolver = mediaResolver
        // The files it finds, or the copies made from them, may have changed.
        mediaCache.removeAll()
        scheduleRebuild(after: rebuildDelay)
    }

    /// Whether a change could change the composition. Conservative: anything
    /// but how clips' pictures look (their transform, opacity, blend mode,
    /// fit, effects, and the look of text and shapes) or the captions, which the compositor
    /// reads from the snapshot, and their volume, rebuilds. The
    /// audio taps read the snapshot too, volume included, and only need building again when a
    /// clip's audio effects change shape: one is added, removed or moved, or
    /// its tail gets longer or shorter.
    ///
    /// Asked on every step of a drag, on the main actor, so it goes through
    /// each project once rather than looking up and reordering every clip.
    nonisolated static func needsRebuild(from old: Project, to new: Project) -> Bool {
        func structure(_ project: Project) -> Project {
            var project = project
            project.captions = CaptionTrack()
            for index in project.tracks.indices {
                project.tracks[index].updateEach {
                    $0.effects = []
                    $0.volume = Animatable(1)
                    $0.opacity = Animatable(1)
                    $0.transform = ClipTransform()
                    $0.blendMode = .normal
                    $0.fit = .fit
                    $0.kenBurns = nil
                    // How text and shapes look is drawn from the
                    // snapshot too; only what kind of clip it is counts.
                    switch $0.content {
                    case .text: $0.content = .text(TextContent())
                    case .shape: $0.content = .shape(ShapeContent())
                    case .media, .image: break
                    }
                }
            }
            return project
        }
        return old != new && (structure(old) != structure(new) || old.audioEffectLayouts != new.audioEffectLayouts)
    }

    private func scheduleRebuild(after delay: Duration) {
        guard !isInvalidated else { return }
        rebuildTask?.cancel()
        isBuilding = true
        rebuildTask = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard var builder = self.map({
                CompositionBuilder(project: $0.project, mediaResolver: $0.mediaResolver, snapshot: $0.snapshot)
            }) else { return }
            builder.usesProxies = self?.usesProxies ?? false
            builder.mediaCache = self?.mediaCache
            // Builds off the main actor; only cancelling throws.
            guard let built = try? await builder.build(), !Task.isCancelled else { return }
            self?.install(built)
        }
    }

    /// Swaps in a newly built composition where the old one was.
    private func install(_ built: BuiltComposition) {
        guard !isInvalidated else { return }
        rebuildTask = nil
        isBuilding = false
        composition = built
        let time = pendingSeek?.time ?? currentTime
        let item = built.makePlayerItem()
        playbackError = nil
        player.replaceCurrentItem(with: item)
        observeTime()
        observeEnd(of: item)
        observeStatus(of: item)
        // The old item's seeks are moot; start over at the same time.
        seekInFlight = nil
        pendingSeek = (min(time, duration), .zero)
        startNextSeek()
        if isPlaying { player.rate = rate }
    }

    // MARK: - Transport

    public func play() {
        guard hasContent, playbackError == nil else { return }
        playRange = nil
        // From the end, play from the start again.
        if let composition, currentTime >= min(duration, composition.duration) {
            seek(to: .zero)
        }
        isPlaying = true
        rate = 1
        player.play()
    }

    /// Plays at a rate, as J, K and L shuttle: 2 is twice as fast, -1 plays
    /// backwards, and 0 pauses. Forwards from the end starts again from the
    /// start; backwards stops at the start.
    public func shuttle(at rate: Float) {
        guard rate != 0 else { return pause() }
        guard hasContent, playbackError == nil else { return }
        playRange = nil
        if rate > 0, let composition, currentTime >= min(duration, composition.duration) {
            seek(to: .zero)
        }
        guard rate > 0 || currentTime > .zero else { return }
        // Backwards from a tail ringing on past the end, from the end, or
        // the playhead would sit there until the player got back to it.
        if rate < 0 { returnFromTail() }
        isPlaying = true
        self.rate = rate
        player.rate = rate
    }

    /// Plays a stretch of the timeline from its start, stopping at its end,
    /// or going round again and again with `loops`.
    public func play(range: CMTimeRange, loops: Bool) {
        let range = range.intersection(CMTimeRange(start: .zero, duration: duration))
        guard hasContent, playbackError == nil, range.duration > .zero else { return }
        seek(to: range.start)
        playRange = range
        loopsRange = loops
        isPlaying = true
        rate = 1
        player.rate = 1
    }

    public func pause() {
        playRange = nil
        isPlaying = false
        player.pause()
        // Where the player stopped, rather than where the last update said.
        if pendingSeek == nil, seekInFlight == nil, player.currentItem != nil {
            currentTime = clamped(player.currentTime())
            returnFromTail()
        }
    }

    /// Brings the player back to the end of the timeline if it stopped in a
    /// tail ringing on after it, where the composition outlasts the project:
    /// the playhead never goes past the end, so the picture shouldn't either.
    private func returnFromTail() {
        guard player.currentTime() > duration else { return }
        seek(to: duration)
    }

    public func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    /// Moves the playhead to exactly a time.
    public func seek(to time: CMTime) {
        chase(time, tolerance: .zero)
    }

    public func goToStart() {
        pause()
        seek(to: .zero)
    }

    public func goToEnd() {
        pause()
        seek(to: duration)
    }

    /// Pauses and moves the playhead one frame along the project's frame
    /// grid; a negative count steps back.
    public func step(by count: Int64) {
        pause()
        let frames = self.frames
        // From a time between frames, a step back lands on the frame showing.
        let frame = frames.frame(at: currentTime)
        let isOnFrame = frames.time(ofFrame: frame) == currentTime
        let target = count < 0 && !isOnFrame ? frame + count + 1 : frame + count
        seek(to: frames.time(ofFrame: max(0, target)))
    }

    // MARK: - Scrubbing

    /// Starts dragging the playhead: playback pauses, and resumes when the
    /// drag ends if it was running.
    public func beginScrubbing() {
        guard !isScrubbing else { return }
        isScrubbing = true
        playRange = nil
        wasPlayingBeforeScrub = isPlaying
        if isPlaying {
            player.pause()
            isPlaying = false
        }
    }

    /// Moves the playhead during a drag, showing a nearby frame quickly.
    public func scrub(to time: CMTime) {
        if !isScrubbing { beginScrubbing() }
        chase(time, tolerance: Self.scrubTolerance)
    }

    /// Ends the drag on the exact frame it was let go at.
    public func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        seek(to: pendingSeek?.time ?? currentTime)
        if wasPlayingBeforeScrub { play() }
    }

    @ObservationIgnored private var wasPlayingBeforeScrub = false

    // MARK: - Seeking

    private func chase(_ time: CMTime, tolerance: CMTime) {
        let time = clamped(time)
        currentTime = time
        pendingSeek = (time, tolerance)
        if seekInFlight == nil { startNextSeek() }
    }

    private func startNextSeek() {
        guard let (time, tolerance) = pendingSeek else { return }
        guard player.currentItem != nil else { return }
        pendingSeek = nil
        seekCount += 1
        let id = seekCount
        seekInFlight = id
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekInFlight == id else { return }
                self.seekInFlight = nil
                self.startNextSeek()
            }
        }
    }

    private func clamped(_ time: CMTime) -> CMTime {
        guard time.isNumeric else { return .zero }
        return max(.zero, min(time, duration))
    }

    // MARK: - Observing the player

    /// Follows the playhead about once a frame while playing.
    private func observeTime() {
        let interval = project.settings.frameDuration
        guard timeObserver == nil || interval != timeObserverInterval else { return }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserverInterval = interval
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.playerTimeChanged(time)
            }
        }
    }

    private func playerTimeChanged(_ time: CMTime) {
        // While seeking, the player reports where it's been, not where it's
        // going; the playhead already shows the target.
        guard pendingSeek == nil, seekInFlight == nil, !isScrubbing else { return }
        currentTime = clamped(time)
        // Played backwards to the start, the player stops without saying so.
        if isPlaying, rate < 0, currentTime <= .zero { pause() }
        if isPlaying, let playRange, currentTime >= playRange.end {
            if loopsRange {
                seek(to: playRange.start)
            } else {
                pause()
                seek(to: playRange.end)
            }
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Only playing reaches the end. Paused, the notice is a late
                // one, and the playhead is where the last seek put it.
                guard let self, self.isPlaying else { return }
                if self.loopsRange, let playRange = self.playRange {
                    self.seek(to: playRange.start)
                    self.player.rate = self.rate
                    return
                }
                self.isPlaying = false
                if self.pendingSeek == nil, self.seekInFlight == nil {
                    self.currentTime = self.clamped(self.player.currentTime())
                    self.returnFromTail()
                }
            }
        }
    }

    /// Notices the player giving up on an item, which it otherwise does
    /// silently: the playhead would sit still with the transport playing.
    private func observeStatus(of item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let error = item.error
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.playbackError = error ?? CocoaError(.featureUnsupported)
                self.isPlaying = false
            }
        }
    }

    private func tearDown() {
        isInvalidated = true
        rebuildTask?.cancel()
        rebuildTask = nil
        player.pause()
        isPlaying = false
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
    }
}
