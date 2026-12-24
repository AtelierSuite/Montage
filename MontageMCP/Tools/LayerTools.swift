import CoreMedia
import Foundation
import MontageEngine

private let placement: [String: JSON] = [
    "start": Schema.number("Seconds on the timeline", 0...360_000),
    "duration": Schema.number("Seconds (default 5)", 0...360_000),
]

extension EditTool {
    static let layerTools: [EditTool] = [
        EditTool(definition: ToolDefinition(
            "add_text", "Add Text", .edit,
            "Put text over the video, such as a title or a lower third, on a track above the clips there. Use set_captions for subtitles.",
            Schema.object(
                ClipChanges.merged(placement, ClipChanges.common, ClipChanges.text, ClipChanges.layer), required: ["text", "start"]
            )
        ), actionName: "Action.AddText") { arguments, project in
            try addLayer(.text(TextContent()), arguments, to: &project)
        },

        EditTool(definition: ToolDefinition(
            "add_shape", "Add Shape", .edit, "Put a shape over the video, on a track above the clips there.",
            Schema.object(
                ClipChanges.merged(
                    ["shape": Schema.choice(ShapeContent.Kind.allCases.map(\.rawValue))],
                    placement, ClipChanges.common, ClipChanges.shape, ClipChanges.layer
                ), required: ["shape", "start"]
            )
        ), actionName: "Action.AddShape") { arguments, project in
            let kind = arguments["shape"].string.flatMap(ShapeContent.Kind.init(rawValue:)) ?? .rectangle
            return try addLayer(.shape(.defaults(for: kind)), arguments, to: &project)
        },
    ]

    private static func addLayer(_ content: ClipContent, _ arguments: JSON, to project: inout Project) throws -> JSON {
        let start = project.time(arguments["start"].double ?? 0)
        let duration = project.length(arguments["duration"].double ?? Project.defaultImageDuration.seconds)
        let id = project.insertClip(of: content, at: start, duration: duration)
        var changes = arguments.object ?? [:]
        for key in ["start", "duration", "shape"] { changes[key] = nil }
        try ClipChanges.apply(.object(changes), to: id, in: &project)
        return clipsResult([id], in: project)
    }
}
