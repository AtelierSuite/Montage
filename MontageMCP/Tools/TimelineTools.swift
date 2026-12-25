import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

private let trackID = Schema.string("The track's ID, from get_project")

extension EditTool {
    static let timelineTools: [EditTool] = [
        EditTool(definition: ToolDefinition(
            "delete_range", "Delete Range", .destructive,
            "Take a stretch of time out of every unlocked track, cutting the clips that reach into it.",
            Schema.object([
                "start": Schema.number("Seconds on the timeline", 0...360_000),
                "end": Schema.number("Seconds on the timeline", 0...360_000),
                "ripple": Schema.boolean("Move everything after it back to close the gap (default true)"),
            ], required: ["start", "end"])
        ), actionName: "Action.DeleteRange") { arguments, project in
            let range = try timeRange(arguments, in: project)
            project.removeRange(range, ripple: arguments["ripple"].bool ?? true)
            return ["duration": JSON(seconds: project.duration.seconds)]
        },

        EditTool(definition: ToolDefinition(
            "add_track", "Add Track", .edit, "Add an empty track: video goes on top of the other layers, audio below the other rows.",
            Schema.object(["kind": Schema.choice(["video", "audio"]), "name": Schema.string()], required: ["kind"])
        ), actionName: "Action.AddTrack") { arguments, project in
            let index = project.insertTrack(of: arguments["kind"] == "audio" ? .audio : .video)
            let id = project.tracks[index].id
            if let name = arguments["name"].string { project.renameTrack(id, to: name) }
            return ["track_id": JSON(id: id)]
        },

        EditTool(definition: ToolDefinition(
            "update_track", "Change Track", .edit, "Rename, mute, hide, lock or solo a track, or move it among the others of its kind.",
            Schema.object([
                "track_id": trackID, "name": Schema.string("An empty string takes the name away"),
                "muted": Schema.boolean("Leave its sound out"), "hidden": Schema.boolean("Leave its picture out"),
                "locked": Schema.boolean("Keep its clips from being changed"), "solo": Schema.boolean("Play only soloed tracks"),
                "move": Schema.integer("How many places to move it: 1 is up a layer for video and down a row for audio, -1 back", -100...100),
            ], required: ["track_id"])
        ), actionName: "Action.ChangeTrack") { arguments, project in
            let id = project.tracks[try project.findTrack(arguments["track_id"])].id
            if let name = arguments["name"].string { project.renameTrack(id, to: name) }
            if let isMuted = arguments["muted"].bool { project.setTrackMuted(id, isMuted) }
            if let isHidden = arguments["hidden"].bool { project.setTrackHidden(id, isHidden) }
            if let isLocked = arguments["locked"].bool { project.setTrackLocked(id, isLocked) }
            if let isSolo = arguments["solo"].bool { project.setTrackSolo(id, isSolo) }
            if let offset = arguments["move"].int { project.moveTrack(id, by: offset) }
            return ["track_ids": JSON(ids: project.tracks.map(\.id))]
        },

        EditTool(definition: ToolDefinition(
            "delete_track", "Delete Track", .destructive, "Take a track off the timeline, with its clips.",
            Schema.object(["track_id": trackID], required: ["track_id"])
        ), actionName: "Action.RemoveTrack") { arguments, project in
            let track = project.tracks[try project.findTrack(arguments["track_id"])]
            guard !track.isLocked else { throw ToolError("Track \(track.id.short) is locked.") }
            project.removeTrack(track.id)
            return ["deleted_clips": .number(Double(track.clips.count)), "duration": JSON(seconds: project.duration.seconds)]
        },

        EditTool(definition: ToolDefinition(
            "add_markers", "Add Markers", .edit, "Mark points on the timeline.",
            Schema.object(["markers": Schema.array(Schema.object([
                "time": Schema.number("Seconds on the timeline", 0...360_000), "name": Schema.string(),
                "color": Schema.choice(MarkerColor.allCases.map(\.rawValue)),
            ], required: ["time"]), minimum: 1)], required: ["markers"])
        ), actionName: "Action.AddMarker") { arguments, project in
            var ids: [Marker.ID] = []
            for request in arguments["markers"].array ?? [] {
                let id = project.addMarker(at: project.time(request["time"].double ?? 0))
                if let name = request["name"].string { project.renameMarker(id, to: name) }
                if let color = request["color"].string.flatMap(MarkerColor.init(rawValue:)) { project.setMarkerColor(id, color) }
                ids.append(id)
            }
            return ["marker_ids": JSON(ids: ids)]
        },

        EditTool(definition: ToolDefinition(
            "delete_markers", "Delete Markers", .destructive, "Take markers off the timeline.",
            Schema.object(["marker_ids": Schema.array(Schema.string(), minimum: 1)], required: ["marker_ids"])
        ), actionName: "Action.RemoveMarker") { arguments, project in
            let ids = try find(arguments["marker_ids"], in: project.markers.map(\.id), named: "marker")
            project.removeMarkers(ids)
            return ["deleted_marker_ids": JSON(ids: ids)]
        },

        EditTool(definition: ToolDefinition(
            "set_captions", "Set Captions", .destructive,
            "Add subtitles, which all look alike and play one at a time. A caption runs until its end or the next one's start. "
                + "One starting when another does replaces it.",
            Schema.object([
                "captions": Schema.array(Schema.object([
                    "start": Schema.number("Seconds on the timeline", 0...360_000), "end": Schema.number("Seconds on the timeline", 0...360_000),
                    "text": Schema.string(),
                ], required: ["start", "end", "text"])),
                "replace_all": Schema.boolean("Take off every caption there already is first (default false)"),
            ], required: ["captions"])
        ), actionName: "Action.ChangeCaptions") { arguments, project in
            let captions = try (arguments["captions"].array ?? []).map {
                Caption(timelineRange: try timeRange($0, in: project), text: $0["text"].string ?? "")
            }
            if arguments["replace_all"].bool == true { project.captions.removeAll() }
            project.captions.insert(captions)
            return ["captions": .array(project.captions.captions.map(\.summary))]
        },

        EditTool(definition: ToolDefinition(
            "delete_captions", "Delete Captions", .destructive, "Take captions off the timeline.",
            Schema.object(["caption_ids": Schema.array(Schema.string(), minimum: 1)], required: ["caption_ids"])
        ), actionName: "Action.RemoveCaption") { arguments, project in
            let ids = try find(arguments["caption_ids"], in: project.captions.captions.map(\.id), named: "caption")
            project.captions.remove(ids)
            return ["deleted_caption_ids": JSON(ids: ids)]
        },
    ]

    static func timeRange(_ arguments: JSON, in project: Project) throws -> CMTimeRange {
        let start = project.time(arguments["start"].double ?? 0)
        let end = project.time(arguments["end"].double ?? 0)
        guard end > start else {
            throw ToolError("The end, \(arguments["end"].text), has to be at least a frame after the start, \(arguments["start"].text).")
        }
        return CMTimeRange(start: start, end: end)
    }

    static func find(_ given: JSON, in ids: [UUID], named name: String) throws -> Set<UUID> {
        Set(try given.strings.map { text in
            guard let id = UUID.find(text, in: ids) else { throw ToolError("There's no \(name) \(text). get_project lists them.") }
            return id
        })
    }
}
