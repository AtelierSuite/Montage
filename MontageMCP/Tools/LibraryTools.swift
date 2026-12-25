import CoreGraphics
import Foundation
import MontageEngine

extension EditTool {
    static let settingsSchema: [String: JSON] = [
        "width": Schema.integer("The frame's width in pixels", 16...8192), "height": Schema.integer("The frame's height in pixels", 16...8192),
        "frame_rate": Schema.number("The nearest of 23.976, 24, 25, 29.97, 30, 50, 59.94 and 60 is used", 1...120),
        "color_space": Schema.choice(ProjectColorSpace.allCases.map(\.rawValue), "rec709 for SDR, hlg for HDR"),
    ]

    /// The size to export at for a shorter side this long. A long, thin frame could come to millions of pixels.
    static func exportResolution(shortSide: Int, of project: ProjectSettings) throws -> ExportResolution {
        let resolution = ExportResolution.shortSide(shortSide)
        let size = resolution.size(for: project.renderSize)
        guard max(size.width, size.height) <= 8192 else {
            throw ToolError(
                "A short_side of \(shortSide) makes the frame \(Int(size.width)) × \(Int(size.height)) pixels. The longer side can be 8192 at most."
            )
        }
        return resolution
    }

    static let libraryTools: [EditTool] = [
        EditTool(definition: ToolDefinition(
            "set_project_settings", "Change Project Settings", .edit,
            "Change the video's frame size, frame rate or colours. At another rate, everything moves to the nearest new frame.",
            Schema.object(settingsSchema)
        ), actionName: "Action.ChangeProjectSettings") { arguments, project in
            project.changeSettings(settings(arguments, changing: project.settings))
            return project.settings.json
        },

        EditTool(definition: ToolDefinition(
            "remove_media", "Remove Media", .destructive, "Take media out of the library, and every clip of it off the timeline.",
            Schema.object(["media_ids": Schema.array(Schema.string(), minimum: 1)], required: ["media_ids"])
        ), actionName: "Action.RemoveFromLibrary") { arguments, project in
            let ids = Set(try (arguments["media_ids"].array ?? []).map { try project.findMedia($0).id })
            let clips = project.clips(usingMedia: ids)
            if let locked = clips.first(where: { project.isClipLocked($0.id) }) {
                throw ToolError("Clip \(locked.id.short), made from that media, is on a locked track.")
            }
            project.removeMedia(ids)
            return ["removed_media_ids": JSON(ids: ids), "deleted_clip_ids": JSON(ids: clips.map(\.id))]
        },
    ]

    static func settings(_ arguments: JSON, changing settings: ProjectSettings) -> ProjectSettings {
        var settings = settings
        // Encoders need even sides.
        if let width = arguments["width"].int { settings.renderSize.width = CGFloat(width / 2 * 2) }
        if let height = arguments["height"].int { settings.renderSize.height = CGFloat(height / 2 * 2) }
        if let rate = arguments["frame_rate"].double { settings.frameDuration = ProjectSettings.frameDuration(nearestRate: rate) }
        if let space = arguments["color_space"].string.flatMap(ProjectColorSpace.init(rawValue:)) { settings.colorSpace = space }
        return settings
    }
}
