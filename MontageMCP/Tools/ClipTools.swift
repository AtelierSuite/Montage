import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

private let clipID = Schema.string("The clip's ID, from get_project")
private let clipIDs = Schema.array(Schema.string(), "Clip IDs. Clips linked to them, such as a video's detached sound, come along", minimum: 1)

extension EditTool {
    static let clipTools: [EditTool] = [
        EditTool(definition: ToolDefinition(
            "add_clips", "Add Clips", .edit,
            "Put media from the library on the timeline. Each clip goes on the given track, or on the first of its kind with room, "
                + "or a new one; it never covers other clips. Video clips carry their own sound.",
            Schema.object(["clips": Schema.array(Schema.object([
                "media_id": Schema.string("The media's ID, from get_project"),
                "start": Schema.number("Seconds on the timeline. Left out, the clip follows the last one on its track", 0...360_000),
                "source_start": Schema.number("Seconds into the media to start from (default 0)", 0...360_000),
                "duration": Schema.number("Seconds of the media to use. Left out, the rest of it, or 5 seconds of an image", 0...360_000),
                "track_id": Schema.string("The track to put it on"),
            ], required: ["media_id"]), minimum: 1)], required: ["clips"])
        ), actionName: "Action.AddToTimeline") { arguments, project in
            var added: [Clip.ID] = []
            for request in arguments["clips"].array ?? [] { added.append(try addClip(request, to: &project)) }
            return clipsResult(added, in: project)
        },

        EditTool(definition: ToolDefinition(
            "update_clips", "Change Clips", .edit,
            "Change how clips look, sound and play. Only the settings given change. A setting given here applies to the whole clip and "
                + "replaces its keyframes; use set_keyframes to change it over time.",
            Schema.object([
                "clips": Schema.array(Schema.object(
                    ClipChanges.merged(["clip_id": clipID], ClipChanges.common, ClipChanges.media, ClipChanges.text, ClipChanges.shape, ClipChanges.layer),
                    required: ["clip_id"]
                ), minimum: 1),
                "ripple": Schema.boolean("When a speed change alters a clip's length, move the clips after it along (default false: a longer clip stops at the next one)"),
            ], required: ["clips"])
        ), actionName: "Inspector.Action.ChangeClip") { arguments, project in
            var changed: [Clip.ID] = []
            for request in arguments["clips"].array ?? [] {
                let id = try project.findUnlockedClip(request["clip_id"]).clip.id
                var changes = request.object ?? [:]
                changes["clip_id"] = nil
                try ClipChanges.apply(.object(changes), to: id, in: &project, ripple: arguments["ripple"].bool ?? false)
                changed.append(id)
            }
            return clipsResult(changed, in: project)
        },

        EditTool(definition: ToolDefinition(
            "set_keyframes", "Set Keyframes", .edit,
            "Animate one setting of a clip, replacing its keyframes. Between keyframes the value moves smoothly; before the first and after the "
                + "last it holds. An empty list stops the animation at its first value.",
            Schema.object([
                "clip_id": clipID,
                "property": Schema.choice(["opacity", "volume", "position", "scale", "rotation"]),
                "keyframes": Schema.array(Schema.object([
                    "time": Schema.number("Seconds from the clip's start", 0...360_000),
                    "value": Schema.number("For every property but position: opacity and volume 0 to 1, scale 1 is normal, rotation in degrees"),
                    "x": Schema.number("For position: 0 is the frame's left edge, 1 its right", -2...3),
                    "y": Schema.number("For position: 0 is the frame's top, 1 its bottom", -2...3),
                    "interpolation": Schema.choice(Interpolation.toolNames.map(\.name), "How it moves to the next keyframe (default linear)"),
                ], required: ["time"])),
            ], required: ["clip_id", "property", "keyframes"])
        ), actionName: "Inspector.Action.ChangeClip") { arguments, project in
            let clip = try project.findUnlockedClip(arguments["clip_id"]).clip
            let property = arguments["property"].string ?? ""
            let requests = arguments["keyframes"].array ?? []
            if property == "volume", clip.mediaID == nil { throw ToolError("Text and shapes have no sound.") }

            func keyframes<Value>(_ value: (JSON) throws -> Value) throws -> [Keyframe<Value>] {
                var keyframes: [CMTime: Keyframe<Value>] = [:]
                for request in requests {
                    let time = project.time(request["time"].double ?? 0)
                    guard time <= clip.duration else {
                        throw ToolError("A keyframe at \(request["time"].text) seconds is past the clip's end, at \(JSON(seconds: clip.duration.seconds).text).")
                    }
                    let name = request["interpolation"].string
                    let interpolation = Interpolation.toolNames.first { $0.name == name }?.interpolation ?? .linear
                    keyframes[time] = Keyframe(time: time, value: try value(request), interpolation: interpolation)
                }
                return Array(keyframes.values)
            }
            func number(_ range: ClosedRange<Double>) throws -> [Keyframe<Double>] {
                try keyframes {
                    guard let value = $0["value"].double, range.contains(value) else {
                        throw ToolError("Each \(property) keyframe needs a value from \(range.lowerBound) to \(range.upperBound).")
                    }
                    return value
                }
            }
            func animate<Value>(_ parameter: inout MontageEngine.Animatable<Value>, _ keyframes: [Keyframe<Value>]) {
                parameter = MontageEngine.Animatable(parameter.value(at: .zero), keyframes: keyframes)
            }

            var changed = clip
            switch property {
            case "opacity": animate(&changed.opacity, try number(0...1))
            case "volume": animate(&changed.volume, try number(0...1))
            case "rotation": animate(&changed.transform.rotation, try number(-36_000...36_000))
            case "scale":
                changed.kenBurns = nil
                animate(&changed.transform.scale, try number(0.01...20))
            default:
                changed.kenBurns = nil
                animate(&changed.transform.position, try keyframes {
                    guard let x = $0["x"].double, let y = $0["y"].double else { throw ToolError("Each position keyframe needs x and y.") }
                    return CGPoint(x: x, y: y)
                })
            }
            project.updateClip(clip.id) { $0 = changed }
            return clipsResult([clip.id], in: project)
        },

        EditTool(definition: ToolDefinition(
            "move_clips", "Move Clips", .destructive,
            "Move clips together along the timeline, to other tracks, or both. Whatever they land on is cut away under them.",
            Schema.object([
                "clip_ids": clipIDs,
                "start": Schema.number("Where the earliest of them should start, in seconds on the timeline", 0...360_000),
                "offset": Schema.number("Or how many seconds to move them: later, or earlier when negative", -360_000...360_000),
                "track_offset": Schema.integer(
                    "How many tracks to move: 1 is up a layer for video and down a row for audio, -1 back. One past the last makes a new track", -100...100
                ),
            ], required: ["clip_ids"])
        ), actionName: "Action.MoveClip") { arguments, project in
            let first = try project.findUnlockedClip(arguments["clip_ids"].array?.first ?? .null)
            let ids = try project.findClips(arguments["clip_ids"])
            let earliest = project.tracks.flatMap(\.clips).filter { ids.contains($0.id) }.map(\.timelineStart).min() ?? .zero
            guard arguments["start"].isNull || arguments["offset"].isNull else { throw ToolError("Give start or offset, not both.") }
            var offset = CMTime(mediaSeconds: arguments["offset"].double ?? 0)
            if let start = arguments["start"].double { offset = project.time(start) - earliest }
            let kind = project.tracks[first.trackIndex].kind
            project.moveClips(ids, by: offset, trackOffsets: [kind: arguments["track_offset"].int ?? 0])
            return clipsResult(ids, in: project)
        },

        EditTool(definition: ToolDefinition(
            "trim_clip", "Trim Clip", .edit,
            "Move a clip's start, its end, or both, using more or less of its media. An edge stops where the media runs out.",
            Schema.object([
                "clip_id": clipID,
                "start": Schema.number("The new start, in seconds on the timeline", 0...360_000),
                "end": Schema.number("The new end, in seconds on the timeline", 0...360_000),
                "style": Schema.choice(["trim", "ripple", "roll"], """
                    trim (default) leaves the other clips alone, stopping at them. ripple moves the clips after it so no gap opens; a rippled \
                    start takes that much off the front, and the clip stays where it starts. roll moves the cut shared with the next clip over
                    """),
            ], required: ["clip_id"])
        ), actionName: "Action.TrimClip") { arguments, project in
            let clip = try project.findUnlockedClip(arguments["clip_id"]).clip
            guard !arguments["start"].isNull || !arguments["end"].isNull else { throw ToolError("Give a start, an end or both.") }
            let style: TrimStyle = switch arguments["style"].string {
            case "ripple": .ripple
            case "roll": .roll
            default: .trim
            }
            // The end first: rippling the start moves the end from where it was asked for.
            if let end = arguments["end"].double {
                project.trimClip(clip.id, edge: .end, to: project.time(end), style: style, followingLinks: true, syncingTracks: false)
            }
            if let start = arguments["start"].double {
                project.trimClip(clip.id, edge: .start, to: project.time(start), style: style, followingLinks: true, syncingTracks: false)
            }
            return clipsResult([clip.id], in: project)
        },

        EditTool(definition: ToolDefinition(
            "split_clips", "Split Clips", .edit,
            "Cut clips in two at one or more times. The part before each cut keeps the clip's ID, and the part after gets a new one.",
            Schema.object([
                "times": Schema.array(Schema.number(nil, 0...360_000), "Seconds on the timeline", minimum: 1),
                "clip_ids": Schema.array(Schema.string(), "The clips to cut. Left out, every clip under the times on unlocked tracks"),
            ], required: ["times"])
        ), actionName: "Action.Split") { arguments, project in
            var ids: Set<Clip.ID>?
            if arguments["clip_ids"].array?.isEmpty == false { ids = try project.findClips(arguments["clip_ids"]) }
            var added: [Clip.ID] = []
            for time in (arguments["times"].array ?? []).compactMap(\.double) {
                let new = project.splitClips(ids, at: project.time(time))
                ids?.formUnion(new)
                added += new
            }
            guard !added.isEmpty else { throw ToolError("No clip could be cut there: a cut has to be inside a clip, a frame or more from its ends.") }
            return clipsResult(added, in: project).merging(["duration": JSON(seconds: project.duration.seconds)])
        },

        EditTool(definition: ToolDefinition(
            "delete_clips", "Delete Clips", .destructive, "Take clips off the timeline. Their media stays in the library.",
            Schema.object([
                "clip_ids": clipIDs,
                "ripple": Schema.boolean("Move the clips after them on their tracks back to close the gaps (default false)"),
            ], required: ["clip_ids"])
        ), actionName: "Action.Delete") { arguments, project in
            let ids = try project.findClips(arguments["clip_ids"])
            if arguments["ripple"].bool == true { project.rippleDeleteClips(ids) } else { project.removeClips(ids) }
            return ["deleted_clip_ids": JSON(ids: ids), "duration": JSON(seconds: project.duration.seconds)]
        },

        EditTool(definition: ToolDefinition(
            "detach_audio", "Detach Audio", .edit,
            "Split a video clip's sound off into a linked clip on an audio track, to edit it apart from the picture.",
            Schema.object(["clip_id": clipID], required: ["clip_id"])
        ), actionName: "Action.DetachAudio") { arguments, project in
            let clip = try project.findUnlockedClip(arguments["clip_id"]).clip
            guard let audio = project.detachAudio(from: clip.id) else { throw ToolError("Clip \(clip.id.short) has no sound to detach.") }
            return clipsResult([clip.id, audio], in: project)
        },

        EditTool(definition: ToolDefinition(
            "set_transition", "Set Transition", .edit,
            "Put a transition where a clip meets the next on its track, in place of any there, or take it off. On an audio track, it crossfades the sound.",
            Schema.object([
                "clip_id": Schema.string("The clip before the cut"),
                "kind": Schema.choice(ClipTransition.Kind.allCases.map(\.rawValue) + ["none"], "Default crossDissolve"),
                "duration": Schema.number("Seconds, centred on the cut (default 1)", 0.02...60),
                "direction": Schema.choice(ClipTransition.Direction.allCases.map(\.rawValue), "Which way a wipe, push or slide moves"),
            ], required: ["clip_id"])
        ), actionName: "Action.ChangeTransition") { arguments, project in
            let (trackIndex, clip) = try project.findUnlockedClip(arguments["clip_id"])
            guard let next = project.tracks[trackIndex].clips.first(where: { $0.timelineStart == clip.timelineRange.end }) else {
                throw ToolError("No clip starts where clip \(clip.id.short) ends, so there's no cut for a transition.")
            }
            let name = arguments["kind"].string ?? ClipTransition.Kind.crossDissolve.rawValue
            guard let kind = ClipTransition.Kind(rawValue: name) else {
                guard let existing = project.transition(from: clip.id, to: next.id) else { throw ToolError("There's no transition there to take off.") }
                project.removeTransitions([existing.id])
                return ["removed": true]
            }
            let id = project.addTransition(kind, from: clip.id, to: next.id, duration: project.length(arguments["duration"].double ?? 1))
            if let id, let direction = arguments["direction"].string.flatMap(ClipTransition.Direction.init(rawValue:)) {
                project.setDirection(ofTransition: id, to: direction)
            }
            return project.placedTransitions().first { $0.transition.id == id }?.transition.summary ?? [:]
        },
    ]

    static func clipsResult(_ ids: some Sequence<Clip.ID>, in project: Project) -> JSON {
        ["clips": .array(ids.compactMap { id in
            project.clip(id: id).map { project.summary(of: $0.clip).merging(["track_id": JSON(id: $0.track.id)]) }
        })]
    }

    private static func addClip(_ request: JSON, to project: inout Project) throws -> Clip.ID {
        let item = try project.findMedia(request["media_id"])
        let kind = Project.trackKind(for: item.kind)
        var sourceStart = CMTime.zero
        var duration = project.length(request["duration"].double ?? Project.defaultImageDuration.seconds)
        if item.kind != .image {
            let length = item.metadata.duration
            sourceStart = CMTime(mediaSeconds: request["source_start"].double ?? 0)
            let rest = length - sourceStart
            guard rest > .zero else {
                throw ToolError("\"\(item.name)\" is \(JSON(seconds: length.seconds).text) seconds long, so it can't start at \(request["source_start"].text).")
            }
            // Shorter than a frame, media is used whole.
            let available = max(project.frames.floor(rest), min(rest, project.minimumClipDuration))
            if let asked = request["duration"].double, project.time(asked) - available >= project.minimumClipDuration {
                throw ToolError("\"\(item.name)\" has \(JSON(seconds: rest.seconds).text) seconds from there, not \(JSON(seconds: asked).text).")
            }
            duration = request["duration"].isNull ? available : min(duration, available)
        }

        var trackIndex: Int?
        if !request["track_id"].isNull {
            let index = try project.findTrack(request["track_id"])
            guard project.tracks[index].kind == kind else {
                throw ToolError("Track \(project.tracks[index].id.short) is \(project.tracks[index].kind.rawValue), and \"\(item.name)\" goes on \(kind.rawValue) tracks.")
            }
            trackIndex = index
        }
        let follows = trackIndex ?? project.tracks.firstIndex { $0.kind == kind && !$0.isLocked }
        let start = request["start"].double.map { project.time($0) } ?? project.frames.ceiling(follows.map { project.tracks[$0].end } ?? .zero)
        let clip = Clip(content: item.content, sourceRange: CMTimeRange(start: sourceStart, duration: duration), timelineStart: start)
        if let trackIndex {
            try project.place(clip, onTrackAt: trackIndex)
        } else {
            project.placeWithRoom(clip, kind: kind)
        }
        return clip.id
    }
}
