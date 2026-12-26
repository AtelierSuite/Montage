import CoreMedia
import MontageEngine
import SwiftUI

/// The timeline: a ruler over the project's tracks, each named in a header
/// down the leading edge, with the playhead across them all. The corner
/// above the headers shows where the playhead is, and dragging along the
/// ruler moves it.
///
/// The ruler and every clip are drawn in one canvas (`TimelineCanvas`), with
/// the gestures over it working out what's under them through
/// `TimelineLayout`:
/// - A tap or click selects a clip, or with `selectsMultiple`, Command or
///   Shift, adds it to the selection or takes it out. On a transition, it
///   selects the transition. Elsewhere it clears the selection.
/// - A long press then a drag moves clips, along their tracks and onto
///   others; on a Mac, a drag does.
/// - The same from empty space draws a rectangle that selects the clips it
///   crosses, adding them to the selection with `selectsMultiple`, Command
///   or Shift.
/// - The handles at the ends of selected clips, and of the clip under the
///   pointer on a Mac, trim them, in the editor's trim style, and the dots
///   along the top of those with sound drag how long it fades in and out.
/// - Right-clicking a clip, or long-pressing one on iOS and letting go
///   without moving it, brings up its menu.
/// - Pinching zooms about where the pinch is.
/// - Media dragged from the library goes where it's dropped.
/// - Tapping a marker in the ruler selects it and goes to it; dragging one
///   moves it.
/// - With the timeline focused, keys edit: J, K and L shuttle, I and O mark
///   a range, M adds a marker, ; and ' go to the previous and next marker, B splits, T adds a cross dissolve, Delete
///   deletes and Shift-Delete ripple deletes, N turns snapping on and off,
///   and + and - zoom.
///
/// Drags snap to the playhead, markers and clip edges, showing a line where
/// they've snapped. Taken near either end of the part in sight, a move, trim
/// or selection rectangle scrolls the lanes along, faster the nearer the
/// edge.
struct TimelineView: View {
    @Environment(ProjectEditor.self) private var editor
    @Environment(\.displayScale) private var displayScale

    private let headerWidth = 112.0
    /// Room after the last clip, to see that it's the end.
    private let trailingRoom = 120.0
    /// The lanes' coordinate space, that every gesture's location is in.
    private static let space = "Timeline.Lanes"
    /// The space of the part of the lanes in sight, which stays put as they
    /// scroll. Drags that scroll the lanes along are measured in it, so a
    /// finger held still stays still in it, and turned into the lanes' space
    /// through `scrollOffset`.
    private static let viewportSpace = "Timeline.Viewport"
    private static let autoScroll = TimelineAutoScroll()

    /// The size of the visible part of the lanes.
    @State private var viewport = CGSize.zero
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    /// How far the lanes are scrolled along.
    @State private var scrollOffset = 0.0
    @State private var drag: TimelineDrag?
    /// Where the pointer of a move or trim is, in the viewport's space, for
    /// scrolling to follow it while it's held near an edge.
    @State private var dragPointer: CGPoint?
    /// Whether the pointer is near enough an edge to scroll the lanes along.
    @State private var isAutoScrolling = false
    /// The selection rectangle being drawn, if one is.
    @State private var marquee: Marquee?
    /// Whether a move or trim gesture is under way. It goes back to false
    /// however the gesture stops, including when the system cancels it
    /// without ending it, so the drag never outlives it.
    @GestureState private var isDragGestureActive = false
    /// Whether a drag along the ruler is under way, as `isDragGestureActive`.
    @GestureState private var isRulerDragActive = false
    /// The pinch under way: the zoom it began at, and the time and place in
    /// the view it's kept over.
    @State private var pinch: (pointsPerSecond: Double, time: Double, x: Double)?
    /// The marker taken hold of in the ruler, and whether it's been moved.
    @State private var markerDrag: (id: Marker.ID, moved: Bool)?
    /// Whether the drag along the ruler is scrubbing, rather than a marker's.
    @State private var isScrubbing = false
    /// The clip under the pointer. Kept rather than the pointer's place, so
    /// the timeline is only redrawn when the pointer moves onto another clip.
    @State private var hoveredClip: Clip.ID?
    @State private var thumbnails: [MediaItem.ID: CGImage] = [:]
    @State private var stripFrames: [StripFrame: CGImage] = [:]
    /// The file each thumbnail was made from, so it's made again once its
    /// item is relinked to another.
    @State private var thumbnailLocations: [MediaItem.ID: MediaLocation] = [:]
    @State private var waveforms: [MediaItem.ID: WaveformPeaks] = [:]
    /// The media each waveform was read for, so one is read again once its
    /// item is relinked to another file.
    @State private var waveformSources: [MediaItem.ID: MediaItem] = [:]
    /// Counts the long presses that picked clips up, for a tap of feedback.
    @State private var pickUps = 0
    /// The track being named, and the name typed for it so far.
    @State private var renamingTrack: Track?
    @State private var trackName = ""
    #if os(iOS)
    /// The clip whose menu was last asked for by a long press.
    @State private var clipMenu: ClipMenuRequest?
    #endif
    @FocusState private var isFocused: Bool

    /// The App Store screenshots start at the main track and the sound below
    /// it, past the lanes of titles above.
    private var initialAnchor: UnitPoint {
        #if DEBUG
        UserDefaults.standard.double(forKey: "ScreenshotTime") > 0 ? .bottom : .top
        #else
        .top
        #endif
    }

    var body: some View {
        let layout = TimelineLayout(project: editor.project, pointsPerSecond: editor.timeline.pointsPerSecond)
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                headers(layout)
                ScrollView(.horizontal) {
                    lanes(layout)
                }
                .scrollPosition($scrollPosition)
                // A drag that moves clips, trims them or selects them doesn't
                // scroll too.
                .scrollDisabled(isDragging)
                .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x } action: { scrollOffset = $1 }
                .coordinateSpace(.named(Self.viewportSpace))
                .task(id: isAutoScrolling) { await autoScrollWhileNearAnEdge() }
                .background {
                    PlayheadFollower(
                        pointsPerSecond: layout.pointsPerSecond, visibleRange: scrollOffset...(scrollOffset + viewport.width),
                        isDragging: isDragging, scrollPosition: $scrollPosition
                    )
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .defaultScrollAnchor(initialAnchor, for: .initialOffset)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            viewport = CGSize(width: max(0, size.width - headerWidth), height: size.height)
        }
        .simultaneousGesture(pinching)
        .captionFiles(editor: editor)
        .background(.background.secondary)
        .alert("Timeline.Track.NameTitle", isPresented: isNamingTrack) {
            TextField("Timeline.Track.Name", text: $trackName)
            Button("Timeline.Track.Save", action: saveTrackName)
            Button("Relink.Cancel", role: .cancel) {}
        }
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down, action: keyPressed)
        #else
        // Focusing a view on iOS brings up the software keyboard, so a
        // hardware keyboard's keys come as shortcuts instead.
        .background { shortcuts }
        #endif
        .task(id: thumbnailRequests) { await loadThumbnails() }
        .task(id: stripRequests) { await loadStripFrames() }
        // Again once missing media turns up, or media files arrive, to read
        // the waveforms that couldn't be read before.
        .task(id: WaveformRequests(media: waveformRequests, missing: editor.missingMediaIDs, arrivals: editor.mediaArrivals)) {
            await loadWaveforms()
        }
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .medium), trigger: pickUps)
        .sensoryFeedback(.alignment, trigger: drag?.snap?.point)
        #endif
    }

    /// As wide as the project runs, with room to spare.
    private func contentWidth(_ layout: TimelineLayout) -> Double {
        max(viewport.width, layout.x(editor.project.duration) + trailingRoom)
    }

    // MARK: - Headers

    private func headers(_ layout: TimelineLayout) -> some View {
        VStack(spacing: 0) {
            TimecodeLabel()
                .padding(.leading, 8)
                .frame(width: headerWidth, height: TimelineLayout.rulerHeight, alignment: .leading)
            Divider()
            if layout.captionHeight > 0 {
                TimelineCaptionHeader()
                    .frame(width: headerWidth, height: layout.captionHeight - 1, alignment: .leading)
                Divider()
            }
            ForEach(layout.rows) { row in
                header(row)
                    .frame(width: headerWidth, height: TimelineLayout.trackHeight - 1, alignment: .leading)
                Divider()
            }
        }
        // Held to its width: the dividers would otherwise take half the
        // timeline's.
        .frame(width: headerWidth)
    }

    private func header(_ row: TimelineLayout.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                switch row.kind {
                case .video: Label { headerTitle(row, default: "Timeline.Track.Video") } icon: { Image(systemName: "film") }
                case .audio: Label { headerTitle(row, default: "Timeline.Track.Audio") } icon: { Image(systemName: "waveform") }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            // On one line, shrunk to fit where a translation runs long.
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            if let track = row.track {
                trackToggles(track)
            }
        }
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        // The empty lanes of a project without tracks have none to name.
        .onTapGesture(count: 2) { rename(row.track) }
        .contextMenu {
            if let track = row.track {
                Button("Timeline.Track.Rename", systemImage: "pencil") { rename(track) }
                Section {
                    if track.kind == .video {
                        Button(track.isHidden ? "Timeline.Track.Show" : "Timeline.Track.Hide",
                               systemImage: track.isHidden ? "eye" : "eye.slash") {
                            editor.setTracksHidden([track.id], !track.isHidden)
                        }
                    }
                    Button(track.isMuted ? "Timeline.Track.Unmute" : "Timeline.Track.Mute",
                           systemImage: track.isMuted ? "speaker.wave.2" : "speaker.slash") {
                        editor.setTracksMuted([track.id], !track.isMuted)
                    }
                    Button(track.isSolo ? "Timeline.Track.Unsolo" : "Timeline.Track.Solo",
                           systemImage: track.isSolo ? "headphones.slash" : "headphones") {
                        editor.setTrackSolo(track.id, !track.isSolo)
                    }
                    Button(track.isLocked ? "Timeline.Track.Unlock" : "Timeline.Track.Lock",
                           systemImage: track.isLocked ? "lock.open" : "lock") {
                        editor.setTrackLocked(track.id, !track.isLocked)
                    }
                }
                Section {
                    Button("Timeline.Track.MoveUp", systemImage: "arrow.up") { editor.moveTrackUp(track.id, true) }
                        .disabled(!editor.canMoveTrackUp(track.id, true))
                    Button("Timeline.Track.MoveDown", systemImage: "arrow.down") { editor.moveTrackUp(track.id, false) }
                        .disabled(!editor.canMoveTrackUp(track.id, false))
                }
                Section {
                    Button("Timeline.Track.Delete", systemImage: "trash", role: .destructive) { editor.removeTrack(track.id) }
                    Button("Timeline.Track.DeleteEmpty", systemImage: "rectangle.stack.badge.minus") { editor.removeEmptyTracks() }
                        .disabled(!editor.hasEmptyTracks)
                }
            }
        }
    }

    /// Buttons that hide a video track's picture and mute a track's sound,
    /// lit while the track is on.
    private func trackToggles(_ track: Track) -> some View {
        HStack(spacing: 0) {
            if track.kind == .video {
                trackToggle(
                    isOn: !track.isHidden, on: "eye", off: "eye.slash",
                    label: track.isHidden ? "Timeline.Track.Show" : "Timeline.Track.Hide"
                ) { editor.setTracksHidden([track.id], !track.isHidden) }
            }
            trackToggle(
                isOn: !track.isMuted, on: "speaker.wave.2", off: "speaker.slash",
                label: track.isMuted ? "Timeline.Track.Unmute" : "Timeline.Track.Mute"
            ) { editor.setTracksMuted([track.id], !track.isMuted) }
            trackToggle(
                isOn: !track.isSolo, on: "headphones", off: "headphones", offColor: .yellow,
                label: track.isSolo ? "Timeline.Track.Unsolo" : "Timeline.Track.Solo"
            ) { editor.setTrackSolo(track.id, !track.isSolo) }
            trackToggle(
                isOn: !track.isLocked, on: "lock.open", off: "lock.fill", offColor: .red,
                label: track.isLocked ? "Timeline.Track.Unlock" : "Timeline.Track.Lock"
            ) { editor.setTrackLocked(track.id, !track.isLocked) }
        }
    }

    private func trackToggle(
        isOn: Bool, on: String, off: String, offColor: Color = .orange, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: isOn ? on : off)
                .font(.system(size: 11))
                .foregroundStyle(isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(offColor))
                .frame(width: 24, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }

    /// The track's name, or what kind of track it is when it has none.
    private func headerTitle(_ row: TimelineLayout.Row, default kind: LocalizedStringKey) -> Text {
        if let name = row.track?.name { Text(verbatim: name) } else { Text(kind) }
    }

    private var isNamingTrack: Binding<Bool> {
        Binding { renamingTrack != nil } set: { if !$0 { renamingTrack = nil } }
    }

    private func rename(_ track: Track?) {
        guard let track else { return }
        trackName = track.name ?? ""
        renamingTrack = track
    }

    private func saveTrackName() {
        defer { renamingTrack = nil }
        guard let track = renamingTrack else { return }
        editor.renameTrack(track.id, to: trackName)
    }

    // MARK: - Lanes

    private func lanes(_ layout: TimelineLayout) -> some View {
        let width = contentWidth(layout)
        let height = max(layout.height, viewport.height)
        // The canvas covers the part in sight and as much again either side,
        // so it's never caught short while it catches up with a scroll.
        let canvasWidth = min(width, max(viewport.width, 1) * 3)
        let origin = min(max(0, scrollOffset - viewport.width), width - canvasWidth)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(.rect)
                .onTapGesture(coordinateSpace: .named(Self.space)) { tapped(at: $0, layout: layout) }
                .gesture(moving(layout))
                #if os(macOS)
                .contextMenu { clipMenu(for: hoveredClip) }
                #endif
            TimelineCanvas(
                layout: layout, origin: origin, media: mediaByID, frames: editor.playback.frames,
                selected: editor.timeline.selectedClipIDs, selectedTransition: editor.timeline.selectedTransitionID,
                hovered: hoveredClipID, fadeHandles: fadeHandleClips(layout),
                markers: editor.project.markers, selectedMarker: editor.timeline.selectedMarkerID,
                markedIn: editor.timeline.markedIn, markedOut: editor.timeline.markedOut,
                snapTime: drag?.snap?.point.time, syncOffsets: syncOffsets, thumbnails: thumbnails, stripFrames: stripFrames, waveforms: waveforms,
                showsEmptyMessage: editor.project.tracks.allSatisfy(\.clips.isEmpty), viewportWidth: viewport.width
            )
            .frame(width: canvasWidth, height: layout.height)
            .offset(x: origin)
            .accessibilityChildren {
                TimelineAccessibilityElements(layout: layout, visible: origin...(origin + canvasWidth), media: mediaByID)
                    .environment(editor)
            }
            .allowsHitTesting(false)
            Color.clear
                .frame(width: width, height: TimelineLayout.rulerHeight)
                .contentShape(.rect)
                .gesture(scrubbing(layout))
            TimelineRulerElement()
                .frame(width: max(viewport.width, 1), height: TimelineLayout.rulerHeight)
                .offset(x: scrollOffset)
                .allowsHitTesting(false)
            if layout.captionHeight > 0 {
                TimelineCaptionLane(
                    layout: layout, visible: origin...(origin + canvasWidth), space: Self.viewportSpace, dragActivity: $isDragGestureActive
                ) { caption, edge, start, location in
                    if drag == nil {
                        focus()
                        editor.selectCaption(caption.id)
                        drag = TimelineDrag.caption(caption, edge: edge, at: lanePoint(start), layout: layout, editor: editor)
                        #if os(iOS)
                        if edge == nil { pickUps += 1 }
                        #endif
                    }
                    dragged(to: location)
                } onDragEnd: {
                    endDrag()
                }
            }
            trimHandles(layout, visible: origin...(origin + canvasWidth))
            fadeHandles(layout, visible: origin...(origin + canvasWidth))
            TimelineKeyframes(layout: layout, space: Self.space)
            if let rect = marquee?.rect.intersection(CGRect(x: 0, y: 0, width: width, height: height)), !rect.isNull {
                MarqueeRectangle(rect: rect)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        #if os(iOS)
        .background { ClipMenuPresenter(request: clipMenu) { editor.clipMenuActions(for: $0) } }
        #endif
        .overlay(alignment: .topLeading) {
            Playhead(pointsPerSecond: layout.pointsPerSecond)
        }
        .timelineMediaDrop(layout: layout) { ids, location in
            dropped(ids, at: location, layout: layout)
        }
        .coordinateSpace(.named(Self.space))
        .onChange(of: isDragGestureActive) { _, isActive in
            if !isActive { endDrag() }
        }
        .onChange(of: isRulerDragActive) { _, isActive in
            if !isActive { endRulerDrag() }
        }
        // Taken away mid-drag, the drag still ends.
        .onDisappear {
            endDrag()
            endRulerDrag()
        }
        .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
            switch phase {
            case .active(let location):
                let id = layout.clip(at: location)?.clip.id
                if id != hoveredClip { hoveredClip = id }
            case .ended:
                if hoveredClip != nil { hoveredClip = nil }
            }
        }
    }

    private var syncOffsets: [Clip.ID: CMTime] {
        let project = editor.project
        var offsets: [Clip.ID: CMTime] = [:]
        for clip in project.tracks.flatMap(\.clips) where clip.linkID != nil {
            if let offset = project.syncOffset(of: clip.id) { offsets[clip.id] = offset }
        }
        return offsets
    }

    private var mediaByID: [MediaItem.ID: MediaItem] {
        Dictionary(editor.project.media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The clip under the pointer, lit up, unless something's being dragged.
    private var hoveredClipID: Clip.ID? {
        isDragging ? nil : hoveredClip
    }

    /// Whether clips are being moved, trimmed or selected by a rectangle.
    private var isDragging: Bool {
        drag != nil || marquee != nil
    }

    // MARK: - Selecting

    private func tapped(at location: CGPoint, layout: TimelineLayout) {
        focus()
        let extending = editor.timeline.selectsMultiple || Self.isExtendingSelection
        if !extending, let (transition, _) = layout.transition(at: location) {
            editor.selectTransition(transition.id)
        } else if let (clip, _) = layout.clip(at: location) {
            editor.select(clip.id, extending: extending)
        } else if !extending {
            editor.deselectAll()
        }
    }

    /// Whether Command or Shift is held, to add a clicked clip to the
    /// selection rather than select it alone.
    private static var isExtendingSelection: Bool {
        #if os(macOS)
        !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty
        #else
        false
        #endif
    }

    // MARK: - Moving

    /// Moves clips: after a long press on iOS, where a plain drag scrolls,
    /// and straight away on a Mac, which scrolls by trackpad or wheel.
    #if os(macOS)
    private func moving(_ layout: TimelineLayout) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.viewportSpace))
            .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
            .onChanged { value in moveChanged(start: value.startLocation, to: value.location, layout: layout) }
            .onEnded { _ in endDrag() }
    }
    #else
    /// A UIKit recognizer rather than a long press sequenced before a drag,
    /// which held on to touches the lanes' scroll view should have had, so
    /// after media was dropped from the library the timeline wouldn't scroll.
    private func moving(_ layout: TimelineLayout) -> some UIGestureRecognizerRepresentable {
        LongPressDragGesture(space: Self.viewportSpace) { start, location in
            moveChanged(start: start, to: location, layout: layout)
        } ended: { start, moved in
            // Let go where it was picked up, a clip brings up its menu.
            let isStill = !moved && drag != nil && editor.gestureBaseline == editor.project
            endDrag()
            let point = lanePoint(start)
            if isStill, let (clip, _) = layout.clip(at: point) {
                clipMenu = ClipMenuRequest(clipID: clip.id, point: point)
            }
        }
    }
    #endif

    // MARK: - Clip menu

    #if os(macOS)
    @ViewBuilder
    private func clipMenu(for id: Clip.ID?) -> some View {
        if let id {
            let sections = editor.clipMenuActions(for: id)
            ForEach(sections.indices, id: \.self) { index in
                Section {
                    ForEach(sections[index]) { action in
                        Button(action.title, systemImage: action.systemImage, role: action.isDestructive ? .destructive : nil,
                               action: action.perform)
                            .disabled(!action.isEnabled)
                    }
                }
            }
        }
    }
    #endif

    /// Follows a move, with both points in the viewport's space. Begun
    /// away from any clip, it draws a selection rectangle instead.
    private func moveChanged(start: CGPoint, to location: CGPoint, layout: TimelineLayout) {
        if drag == nil, marquee == nil {
            focus()
            let start = lanePoint(start)
            if let move = TimelineDrag.move(at: start, layout: layout, editor: editor) {
                drag = move
                pickUps += 1
            } else {
                let extending = editor.timeline.selectsMultiple || Self.isExtendingSelection
                marquee = Marquee(anchor: start, point: start, base: extending ? editor.timeline.selectedClipIDs : [])
            }
        }
        dragged(to: location)
    }

    private func endDrag() {
        dragPointer = nil
        isAutoScrolling = false
        marquee = nil
        guard drag != nil else { return }
        drag = nil
        editor.endGesture()
    }

    // MARK: - Selecting by rectangle

    /// A selection rectangle being drawn, in the lanes' space, from where it
    /// began to where the pointer is.
    private struct Marquee {
        var anchor: CGPoint
        var point: CGPoint
        /// The clips selected before it, that it adds to. Empty unless it's
        /// extending the selection.
        var base: Set<Clip.ID>

        var rect: CGRect {
            CGRect(
                x: min(anchor.x, point.x), y: min(anchor.y, point.y),
                width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)
            )
        }
    }

    /// Stretches the selection rectangle to a point in the lanes' space, and
    /// selects the clips it now crosses. Selecting isn't an edit, so there's
    /// nothing to undo.
    private func updateMarquee(to point: CGPoint) {
        guard var marquee else { return }
        marquee.point = point
        self.marquee = marquee
        let layout = TimelineLayout(project: editor.project, pointsPerSecond: editor.timeline.pointsPerSecond)
        let crossed = layout.clips(under: marquee.rect).filter { layout.rows[$0.row].track?.isLocked != true }.map(\.clip.id)
        let selection = marquee.base.union(crossed)
        if selection != editor.timeline.selectedClipIDs { editor.timeline.selectedClipIDs = selection }
    }

    // MARK: - Scrolling while dragging

    /// A point in the viewport's space, in the lanes' space.
    private func lanePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + scrollOffset, y: point.y)
    }

    /// Follows the pointer of a move, trim or selection rectangle to a point
    /// in the viewport's space, scrolling the lanes along while it's near either end.
    private func dragged(to point: CGPoint) {
        dragPointer = point
        followDragPointer()
        let isNearAnEdge = Self.autoScroll.speed(atX: point.x, visible: 0...viewport.width) != 0
        if isNearAnEdge != isAutoScrolling { isAutoScrolling = isNearAnEdge }
    }

    /// Brings the drag up to where its pointer is over the lanes, as they
    /// scroll under it.
    private func followDragPointer() {
        guard let dragPointer else { return }
        let point = lanePoint(dragPointer)
        if marquee != nil {
            updateMarquee(to: point)
        } else {
            drag?.update(to: point, editor: editor)
        }
    }

    /// Scrolls the lanes along, a step each frame, while the pointer of a
    /// drag is held near either end, moving what's being dragged with them.
    /// Moving clips past the end makes room for them as they go.
    private func autoScrollWhileNearAnEdge() async {
        guard isAutoScrolling else { return }
        let clock = ContinuousClock()
        var last = clock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let dragPointer, viewport.width > 0 else { return }
            let now = clock.now
            // No more than a tenth of a second at once, should a frame be
            // late, so it never jumps.
            let elapsed = min((now - last) / .seconds(1), 0.1)
            last = now
            let speed = Self.autoScroll.speed(atX: dragPointer.x, visible: 0...viewport.width)
            let layout = TimelineLayout(project: editor.project, pointsPerSecond: editor.timeline.pointsPerSecond)
            let offset = TimelineAutoScroll.offset(
                from: scrollOffset, speed: speed, elapsed: elapsed, maximumOffset: contentWidth(layout) - viewport.width
            )
            guard offset != scrollOffset else { continue }
            // Kept now rather than when the scroll view reports it, so the
            // next step and the drag go on from here.
            scrollOffset = offset
            scrollPosition.scrollTo(x: offset)
            followDragPointer()
        }
    }

    // MARK: - Dropping

    /// Puts media dragged from the library where it's dropped: from the
    /// frame under it, on the track under it if that's of the media's kind
    /// and has room.
    private func dropped(_ ids: [MediaItem.ID], at location: CGPoint, layout: TimelineLayout) -> Bool {
        let ids = ids.filter { editor.project.mediaItem(id: $0) != nil }
        guard !ids.isEmpty else { return false }
        let target = layout.mediaDropTarget(at: location, frames: editor.playback.frames)
        focus()
        editor.insertMedia(ids, at: target.time, onTrack: target.trackID)
        return true
    }

    // MARK: - Trimming

    /// The edges that can be taken hold of to trim: those of the selected
    /// clips in sight, and of the clip under the pointer.
    private func trimHandles(_ layout: TimelineLayout, visible: ClosedRange<Double>) -> some View {
        let selected = editor.timeline.selectedClipIDs
        let hovered = hoveredClipID
        let clips = layout.clips(in: visible).filter {
            (selected.contains($0.clip.id) || $0.clip.id == hovered) && layout.rows[$0.row].track?.isLocked != true
        }
        return ForEach(clips, id: \.clip.id) { clip, row in
            let rect = layout.rect(of: clip, inRow: row)
            trimHandle(clip.id, edge: .start, rect: rect, layout: layout)
            trimHandle(clip.id, edge: .end, rect: rect, layout: layout)
        }
    }

    #if os(macOS)
    /// How far a handle's hit area reaches outside the clip, and in.
    private let handleReach = (outside: 4.0, inside: 6.0)
    #else
    private let handleReach = (outside: 14.0, inside: 20.0)
    #endif

    private func trimHandle(_ id: Clip.ID, edge: ClipEdge, rect: CGRect, layout: TimelineLayout) -> some View {
        // Never more than a third of the clip inside it, so a short clip
        // can still be taken hold of in the middle to move.
        let inside = min(handleReach.inside, rect.width / 3)
        let width = handleReach.outside + inside
        let x = edge == .start ? rect.minX - handleReach.outside : rect.maxX - inside
        return Color.clear
            .frame(width: width, height: rect.height)
            .contentShape(.rect)
            #if os(macOS)
            .pointerStyle(.frameResize(position: edge == .start ? .leading : .trailing, directions: [.inward, .outward]))
            #endif
            .offset(x: x, y: rect.minY)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.viewportSpace))
                    .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
                    .onChanged { value in
                        if drag == nil {
                            focus()
                            if !editor.timeline.selectedClipIDs.contains(id) { editor.select(id) }
                            drag = TimelineDrag.trim(
                                id, edge: edge, at: lanePoint(value.startLocation), layout: layout, editor: editor
                            )
                        }
                        dragged(to: value.location)
                    }
                    .onEnded { _ in endDrag() }
            )
            .accessibilityHidden(true)
    }

    // MARK: - Fading

    /// The clips with sound whose fades can be dragged: the selected ones,
    /// and the one under the pointer.
    private func fadeHandleClips(_ layout: TimelineLayout) -> Set<Clip.ID> {
        let offered = editor.timeline.selectedClipIDs.union(hoveredClipID.map { [$0] } ?? [])
        guard !offered.isEmpty else { return [] }
        return Set(layout.rows.compactMap(\.track).filter { !$0.isLocked }.flatMap { track in
            track.clips.filter { offered.contains($0.id) && AudioEffectsSection.hasSound($0, on: track, in: editor.project) }.map(\.id)
        })
    }

    private func fadeHandles(_ layout: TimelineLayout, visible: ClosedRange<Double>) -> some View {
        let offered = fadeHandleClips(layout)
        return ForEach(layout.clips(in: visible).filter { offered.contains($0.clip.id) }, id: \.clip.id) { clip, row in
            ForEach([ClipEdge.start, .end], id: \.self) { edge in
                if let point = layout.fadeHandle(of: clip, edge: edge, inRow: row) {
                    fadeHandle(clip, edge: edge, at: point, layout: layout)
                }
            }
        }
    }

    private func fadeHandle(_ clip: Clip, edge: ClipEdge, at point: CGPoint, layout: TimelineLayout) -> some View {
        let size = TimelineLayout.fadeHandleSize * 2
        return Color.clear
            .frame(width: size, height: size)
            .contentShape(.rect)
            #if os(macOS)
            .pointerStyle(.frameResize(position: edge == .start ? .leading : .trailing, directions: [.inward, .outward]))
            #endif
            .offset(x: point.x - size / 2, y: point.y - TimelineLayout.fadeHandleSize / 2 - 2)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.viewportSpace))
                    .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
                    .onChanged { value in
                        if drag == nil {
                            focus()
                            if !editor.timeline.selectedClipIDs.contains(clip.id) { editor.select(clip.id) }
                            drag = TimelineDrag.fade(clip, edge: edge, at: lanePoint(value.startLocation), layout: layout, editor: editor)
                        }
                        dragged(to: value.location)
                    }
                    .onEnded { _ in endDrag() }
            )
            .accessibilityHidden(true)
    }

    // MARK: - Scrubbing

    #if os(macOS)
    private let markerReach = 6.0
    #else
    private let markerReach = 12.0
    #endif

    /// Tapping or dragging along the ruler moves the playhead there, onto
    /// the start of the frame under the finger. On a marker, a tap selects
    /// it and goes to it, and a drag moves it.
    private func scrubbing(_ layout: TimelineLayout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($isRulerDragActive) { _, isActive, _ in isActive = true }
            .onChanged { value in
                let time = CMTime(seconds: max(0, layout.seconds(atX: value.location.x)), preferredTimescale: 6000)
                if markerDrag == nil, !isScrubbing {
                    focus()
                    let x = value.startLocation.x
                    let hit = editor.project.markers
                        .filter { abs(layout.x($0.time) - x) <= markerReach }
                        .min { abs(layout.x($0.time) - x) < abs(layout.x($1.time) - x) }
                    if let hit {
                        markerDrag = (hit.id, false)
                        editor.selectMarker(hit.id)
                    } else {
                        isScrubbing = true
                    }
                }
                if let drag = markerDrag {
                    guard drag.moved || abs(value.translation.width) > 3 else { return }
                    markerDrag = (drag.id, true)
                    editor.dragMarker(drag.id, to: time)
                } else {
                    let playback = editor.playback
                    playback.scrub(to: playback.frames.snapped(time))
                }
            }
            .onEnded { _ in
                if let drag = markerDrag, !drag.moved, let marker = editor.project.marker(id: drag.id) {
                    editor.goToMarker(marker)
                }
                endRulerDrag()
            }
    }

    private func endRulerDrag() {
        if markerDrag?.moved == true { editor.endGesture() }
        if isScrubbing { editor.playback.endScrubbing() }
        markerDrag = nil
        isScrubbing = false
    }

    // MARK: - Zooming

    /// Pinching zooms, keeping the time under the pinch where it is.
    private var pinching: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                let timeline = editor.timeline
                if pinch == nil {
                    let x = value.startLocation.x - headerWidth
                    pinch = (timeline.pointsPerSecond, (scrollOffset + x) / timeline.pointsPerSecond, x)
                }
                guard let pinch else { return }
                timeline.pointsPerSecond = pinch.pointsPerSecond
                timeline.zoom(by: value.magnification)
                scrollPosition.scrollTo(x: max(0, pinch.time * timeline.pointsPerSecond - pinch.x))
            }
            .onEnded { _ in pinch = nil }
    }

    /// Zooms by a factor about the playhead, keeping it where it is on
    /// screen, or in sight if it wasn't.
    private func zoom(by factor: Double) {
        let timeline = editor.timeline
        let time = editor.playback.currentTime.seconds
        let x = min(max(time * timeline.pointsPerSecond - scrollOffset, 0), viewport.width)
        timeline.zoom(by: factor)
        scrollPosition.scrollTo(x: max(0, time * timeline.pointsPerSecond - x))
    }

    /// Zooms so the whole project fits across.
    private func zoomToFit() {
        let duration = editor.project.duration.seconds
        guard duration > 0, viewport.width > 0 else { return }
        let timeline = editor.timeline
        timeline.pointsPerSecond = 1
        timeline.zoom(by: (viewport.width - trailingRoom / 2) / duration)
        scrollPosition.scrollTo(x: 0)
    }

    // MARK: - Keys

    /// Takes the keyboard's keys, on a Mac. On iOS they come as shortcuts,
    /// whatever has focus.
    private func focus() {
        #if os(macOS)
        isFocused = true
        #endif
    }

    #if os(iOS)
    /// The keys as buttons nobody sees, as `TransportShortcuts` does.
    private var shortcuts: some View {
        let keys: [(KeyEquivalent, EventModifiers)] = [
            ("j", []), ("k", []), ("l", []), ("i", []), ("o", []), ("x", []), ("m", []), ("b", []), ("t", []), ("n", []),
            (";", []), ("'", []), ("/", []),
            ("=", []), ("-", []), ("z", .shift), (.delete, []), (.delete, .shift), (.escape, []),
        ]
        return ZStack {
            ForEach(keys.indices, id: \.self) { index in
                let (key, modifiers) = keys[index]
                Button(String(key.character)) { _ = perform(key, modifiers: modifiers) }
                    .keyboardShortcut(key, modifiers: modifiers)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif

    private func keyPressed(_ press: KeyPress) -> KeyPress.Result {
        perform(press.key, modifiers: press.modifiers.subtracting([.capsLock, .numericPad])) ? .handled : .ignored
    }

    /// Does what a key does, returning whether it did anything.
    private func perform(_ key: KeyEquivalent, modifiers: EventModifiers) -> Bool {
        keyAction(key, modifiers: modifiers) == .handled
    }

    private func keyAction(_ key: KeyEquivalent, modifiers: EventModifiers) -> KeyPress.Result {
        let playback = editor.playback
        let timeline = editor.timeline
        let character = String(key.character).lowercased()
        if key == .delete || key == .deleteForward {
            guard editor.canDelete else { return .ignored }
            editor.deleteSelection(ripple: modifiers.contains(.shift))
            return .handled
        }
        if key == .escape {
            editor.deselectAll()
            return .handled
        }
        if modifiers == .command, character == "a" {
            editor.selectAllClips()
            return .handled
        }
        if modifiers == .shift, character == "z" {
            zoomToFit()
            return .handled
        }
        guard modifiers.isEmpty || modifiers == .shift else { return .ignored }
        switch character {
        case "j":
            // Again and again, faster backwards.
            playback.shuttle(at: playback.isPlaying && playback.rate < 0 ? max(playback.rate * 2, -8) : -1)
        case "k":
            playback.pause()
        case "l":
            playback.shuttle(at: playback.isPlaying && playback.rate > 0 ? min(playback.rate * 2, 8) : 1)
        case "i":
            editor.markIn()
        case "o":
            editor.markOut()
        case "x":
            editor.clearMarkedRange()
        case "/":
            editor.playMarkedRange(loops: modifiers.contains(.shift))
        case "m":
            editor.addMarkerAtPlayhead()
        case ";":
            editor.goToPreviousMarker()
        case "'":
            editor.goToNextMarker()
        case "b":
            editor.splitAtPlayhead()
        case "t" where modifiers.isEmpty:
            editor.addCrossDissolve()
        case "n":
            timeline.isSnapping.toggle()
        case "=", "+":
            zoom(by: 1.5)
        case "-":
            zoom(by: 1 / 1.5)
        default:
            return .ignored
        }
        return .handled
    }

    // MARK: - Thumbnails and waveforms

    /// The media whose pictures the video clips show, and the size, in
    /// pixels, to make them.
    private struct ThumbnailRequests: Equatable {
        var media: [MediaItem]
        var height: Double
        /// Again once media files arrive, for those that weren't there.
        var arrivals: Int
    }

    private var thumbnailRequests: ThumbnailRequests {
        let onVideo = Set(editor.project.tracks.filter { $0.kind == .video }.flatMap(\.clips).map(\.mediaID))
        let media = editor.project.media.filter { onVideo.contains($0.id) && $0.kind != .audio }
        return ThumbnailRequests(
            media: media,
            height: ((TimelineLayout.trackHeight - TimelineLayout.laneInset * 2) * displayScale).rounded(.up),
            arrivals: editor.mediaArrivals
        )
    }

    /// Makes each picture the clips need that hasn't been made, one at a
    /// time, through the editor's thumbnail cache.
    private func loadThumbnails() async {
        let requests = thumbnailRequests
        for item in requests.media where thumbnails[item.id] == nil || thumbnailLocations[item.id] != item.location {
            guard let url = editor.mediaResolver.url(for: item) else { continue }
            let size = item.metadata.presentationSize
            let aspect = size.width > 0 && size.height > 0 ? size.width / size.height : 16 / 9
            let pixels = CGSize(width: (requests.height * aspect).rounded(.up), height: requests.height)
            let image = await editor.thumbnails.thumbnail(for: item, at: url, filling: pixels)
            guard !Task.isCancelled else { return }
            if thumbnailLocations[item.id] != nil { stripFrames = stripFrames.filter { $0.key.mediaID != item.id } }
            thumbnails[item.id] = image
            thumbnailLocations[item.id] = image == nil ? nil : item.location
        }
    }

    private struct StripRequests: Equatable {
        var frames: [StripFrame]
        var height: Double
    }

    /// The frames the video clips in sight show along them, at this zoom.
    private var stripRequests: StripRequests {
        let layout = TimelineLayout(project: editor.project, pointsPerSecond: editor.timeline.pointsPerSecond)
        let visible = scrollOffset...(scrollOffset + max(viewport.width, 1))
        var frames: [StripFrame] = []
        var seen = Set<StripFrame>()
        for (index, row) in layout.rows.enumerated() {
            guard let track = row.track, track.kind == .video else { continue }
            for clip in track.clips {
                guard let id = clip.mediaID, mediaByID[id]?.kind == .video, let poster = thumbnails[id] else { continue }
                let rect = layout.rect(of: clip, inRow: index)
                for tile in TimelineFilmstrip.tiles(of: clip, mediaID: id, in: rect, poster: poster, visible: visible)
                where seen.insert(tile.frame).inserted {
                    frames.append(tile.frame)
                }
            }
        }
        return StripRequests(frames: frames, height: thumbnailRequests.height)
    }

    /// Makes the frames in sight that haven't been, through the editor's
    /// thumbnail cache, letting go of those long out of sight.
    private func loadStripFrames() async {
        let requests = stripRequests
        if stripFrames.count > 600 {
            let wanted = Set(requests.frames)
            stripFrames = stripFrames.filter { wanted.contains($0.key) }
        }
        for frame in requests.frames where stripFrames[frame] == nil {
            guard let item = mediaByID[frame.mediaID], let url = editor.mediaResolver.url(for: item) else { continue }
            let image = await editor.thumbnails.frame(for: item, at: url, time: frame.time, height: requests.height)
            guard !Task.isCancelled else { return }
            if let image { stripFrames[frame] = image }
        }
    }

    private struct WaveformRequests: Equatable {
        var media: [MediaItem]
        var missing: Set<MediaItem.ID>
        var arrivals: Int
    }

    /// The media with sound whose clips show a waveform: those on audio
    /// tracks, and videos whose sound is still attached.
    private var waveformRequests: [MediaItem] {
        var heard = Set<MediaItem.ID>()
        for track in editor.project.tracks {
            for clip in track.clips where track.kind == .audio || !clip.isAudioDetached {
                if let mediaID = clip.mediaID { heard.insert(mediaID) }
            }
        }
        return editor.project.media.filter { heard.contains($0.id) && $0.kind != .image && $0.metadata.hasAudio }
    }

    /// Reads the sound of each media item the clips need that hasn't been
    /// read, one at a time, through the editor's waveform cache. The canvas
    /// draws them over audio clips, and along the bottom of video clips
    /// whose sound is still attached.
    private func loadWaveforms() async {
        for item in waveformRequests where waveformSources[item.id] != item {
            guard let url = editor.mediaResolver.url(for: item) else { continue }
            let peaks = await editor.waveforms.waveform(for: item, at: url)
            guard !Task.isCancelled else { return }
            // One that couldn't be read is tried again next time.
            guard let peaks else {
                waveforms[item.id] = nil
                waveformSources[item.id] = nil
                continue
            }
            waveformSources[item.id] = item
            waveforms[item.id] = peaks
        }
    }
}

/// Where the playhead is, as timecode. A view of its own, since it changes
/// every frame while playing and nothing else around it needs to.
private struct TimecodeLabel: View {
    @Environment(ProjectEditor.self) private var editor

    var body: some View {
        let playback = editor.playback
        Text(verbatim: playback.frames.timecode(playback.currentTime))
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.secondary)
    }
}

/// The rectangle being dragged out to select clips: a tint with an outline.
private struct MarqueeRectangle: View {
    let rect: CGRect

    var body: some View {
        Rectangle()
            .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1)
            .background(Color.accentColor.opacity(0.12))
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The line across the tracks at the playhead, with a grip at the top.
private struct Playhead: View {
    @Environment(ProjectEditor.self) private var editor
    let pointsPerSecond: Double

    var body: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(width: 1.5)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .top) {
                UnevenRoundedRectangle(cornerRadii: RectangleCornerRadii(bottomLeading: 5, bottomTrailing: 5))
                    .fill(Color.accentColor)
                    .frame(width: 11, height: 10)
            }
            .offset(x: editor.playback.currentTime.seconds * pointsPerSecond - 0.75)
            .allowsHitTesting(false)
    }
}

/// Scrolls the lanes along to keep the playhead in sight: a page at a time
/// while playing, and straight to it when it's moved out of sight while
/// paused, such as by Go to End. Nothing to see; it only watches the time.
private struct PlayheadFollower: View {
    @Environment(ProjectEditor.self) private var editor
    let pointsPerSecond: Double
    let visibleRange: ClosedRange<Double>
    /// Whether clips are being dragged, which keeps the lanes still.
    let isDragging: Bool
    @Binding var scrollPosition: ScrollPosition

    var body: some View {
        Color.clear
            .onChange(of: editor.playback.currentTime) { _, time in
                let playback = editor.playback
                // Dragged along the ruler, the playhead is under the finger.
                guard !playback.isScrubbing, !isDragging, visibleRange.upperBound > visibleRange.lowerBound else { return }
                let x = time.seconds * pointsPerSecond
                let width = visibleRange.upperBound - visibleRange.lowerBound
                if playback.isPlaying {
                    // A page on when it reaches the edge, rather than
                    // following every frame, which would make the clips hard
                    // to watch.
                    let isReversed = playback.rate < 0
                    if x > visibleRange.upperBound - 8 || x < visibleRange.lowerBound {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            scrollPosition.scrollTo(x: max(0, isReversed ? x - width + 24 : x - 24))
                        }
                    }
                } else if x > visibleRange.upperBound - 4 || x < visibleRange.lowerBound {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrollPosition.scrollTo(x: max(0, x - width / 2))
                    }
                }
            }
    }
}

#if os(iOS)
/// A long press, then a drag from where it was pressed, reporting where the
/// press began and where the touch is now, in the named coordinate space.
/// It ends however the touch does, cancelled included.
struct LongPressDragGesture: UIGestureRecognizerRepresentable {
    let space: String
    let changed: (_ start: CGPoint, _ location: CGPoint) -> Void
    /// Where the press began, and whether the touch moved away from there.
    let ended: (_ start: CGPoint, _ moved: Bool) -> Void

    final class Coordinator {
        var start = CGPoint.zero
        var moved = false
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.3
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let location = context.converter.location(in: .named(space))
        switch recognizer.state {
        case .began:
            context.coordinator.start = location
            context.coordinator.moved = false
            changed(location, location)
        case .changed:
            let start = context.coordinator.start
            if hypot(location.x - start.x, location.y - start.y) > 8 { context.coordinator.moved = true }
            changed(start, location)
        case .ended:
            ended(context.coordinator.start, context.coordinator.moved)
        case .cancelled, .failed:
            ended(context.coordinator.start, true)
        default:
            break
        }
    }
}

/// A clip's menu asked for at a point in the lanes. Each request is new,
/// so asking again for the same clip brings the menu up again.
private struct ClipMenuRequest: Equatable {
    let id = UUID()
    let clipID: Clip.ID
    let point: CGPoint
}

/// Brings up a clip's menu as an edit menu at the point it was asked for,
/// since a long press there already picks clips up to move them.
private struct ClipMenuPresenter: UIViewRepresentable {
    let request: ClipMenuRequest?
    let actions: (Clip.ID) -> [[ClipMenuAction]]

    @MainActor
    final class Coordinator: NSObject, @MainActor UIEditMenuInteractionDelegate {
        var shown: UUID?
        var sections: [[ClipMenuAction]] = []
        var interaction: UIEditMenuInteraction?

        func editMenuInteraction(
            _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            UIMenu(children: sections.map { section in
                UIMenu(options: .displayInline, children: section.filter(\.isEnabled).map { action in
                    UIAction(
                        title: action.title, image: UIImage(systemName: action.systemImage),
                        attributes: action.isDestructive ? .destructive : []
                    ) { _ in action.perform() }
                })
            })
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let interaction = UIEditMenuInteraction(delegate: context.coordinator)
        view.addInteraction(interaction)
        context.coordinator.interaction = interaction
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        guard let request, request.id != coordinator.shown else { return }
        coordinator.shown = request.id
        coordinator.sections = actions(request.clipID)
        coordinator.interaction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: request.point))
    }
}
#endif
