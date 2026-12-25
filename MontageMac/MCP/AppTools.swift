import AppKit
import CoreMedia
import MontageEngine
import MontageFormats
import UniformTypeIdentifiers

/// Every tool agents have: those that edit a project, and those that need the app, for its windows, files and exports.
@MainActor
struct AppTools {
    let folders: MCPFolders
    private static let saves = PathReservations()

    private static let project: [String: JSON] = [
        "project_id": Schema.string("The project's ID, from list_projects. Left out, the frontmost project"),
    ]

    var all: [Tool] {
        (projectTools + viewTools + EditTool.all.map(tool(for:)) + exportTools).map { tool in
            guard tool.definition.access != .read else { return tool }
            return Tool(definition: tool.definition) { arguments in
                try await Self.checkNoDialog()
                return try await tool.run(arguments)
            }
        }
    }

    private static func checkNoDialog() throws {
        guard NSApp.modalWindow == nil else {
            throw ToolError("Montage has a dialog open. Ask the user to close it, then try again.")
        }
        guard (NSApp as? Application)?.isQuitting != true else { throw ToolError("Montage is quitting.") }
    }

    private func tool(
        _ definition: ToolDefinition, _ run: @escaping @MainActor @Sendable (JSON) async throws -> JSON
    ) -> Tool {
        Tool(definition: definition) { [.json(try await run($0))] }
    }

    private func tool(for edit: EditTool) -> Tool {
        tool(edit.definition.adding(Self.project)) { arguments in
            let document = try Self.editableDocument(arguments)
            let editor = document.editor
            var project = editor.project
            let result = try edit.apply(arguments, &project)
            if project != editor.project {
                try document.asOneUndoStep {
                    editor.perform(String(localized: String.LocalizationValue(edit.actionName))) { $0 = project }
                }
            }
            return result
        }
    }

    // MARK: - Projects

    private static var documents: [ProjectDocument] {
        let front = NSApp.orderedDocuments.compactMap { $0 as? ProjectDocument }
        let rest = NSDocumentController.shared.documents.compactMap { $0 as? ProjectDocument }.filter { !front.contains($0) }
        return front + rest
    }

    private static func document(_ arguments: JSON) throws -> ProjectDocument {
        let documents = documents
        guard let id = arguments["project_id"].string else {
            guard let front = documents.first else {
                throw ToolError("No project is open. Use create_project or open_project.")
            }
            return front
        }
        guard let found = UUID.find(id, in: documents.map(\.id)), let document = documents.first(where: { $0.id == found }) else {
            throw ToolError("Project \(id) isn't open. list_projects shows those that are.")
        }
        return document
    }

    private static func editableDocument(_ arguments: JSON) throws -> ProjectDocument {
        let document = try document(arguments)
        try document.checkFreeToEdit()
        try document.endUserChanges()
        return document
    }

    private static func summary(of document: ProjectDocument) -> JSON {
        var members: [String: JSON] = [
            "project_id": JSON(id: document.id), "name": .string(document.name),
            "duration": JSON(seconds: document.editor.project.duration.seconds), "unsaved_changes": .bool(document.isDocumentEdited),
        ]
        if let url = document.fileURL { members["path"] = .string(url.path(percentEncoded: false)) }
        return .object(members)
    }

    private var projectTools: [Tool] {
        [
            tool(ToolDefinition(
                "list_projects", "List Projects", .read, "List the open projects, the frontmost first."
            )) { _ in
                ["projects": .array(Self.documents.map(Self.summary(of:)))]
            },

            tool(ToolDefinition(
                "get_project", "Get Project", .read,
                "Everything in a project: its settings, media, tracks, clips, transitions, markers and captions, with their IDs. "
                    + "Only what differs from the defaults is given for each clip."
            ).adding(Self.project)) { arguments in
                let document = try Self.document(arguments)
                let editor = document.editor
                await editor.mediaCheck?.value
                return Self.summary(of: document).merging(editor.project.summary(missingMedia: editor.missingMediaIDs).object ?? [:])
                    .merging(["playhead": JSON(seconds: editor.playback.currentTime.seconds)])
            },

            tool(ToolDefinition(
                "create_project", "Create Project", .edit,
                "Make a new project in a window of its own, and bring it to the front. Match the frame size and rate to the main footage.",
                Schema.object(EditTool.settingsSchema.merging([
                    "path": Schema.string("Where to save it, in an allowed folder. Left out, it's kept unsaved"),
                ]) { $1 })
            )) { arguments in
                let destination = try arguments["path"].string.map { try projectFile(at: $0) }
                guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? ProjectDocument else {
                    throw ToolError("The project couldn't be made.")
                }
                document.editor.amend { $0.changeSettings(EditTool.settings(arguments, changing: $0.settings)) }
                if let destination {
                    let made = document.editor.project
                    do {
                        try await Self.save(document, to: destination)
                    } catch {
                        // Unless the user has started on it.
                        if document.editor.project == made {
                            document.updateChangeCount(.changeCleared)
                            document.close()
                        }
                        throw error
                    }
                }
                return Self.summary(of: document).merging(["settings": document.editor.project.settings.json])
            },

            tool(ToolDefinition(
                "open_project", "Open Project", .edit, "Open a .montage project from an allowed folder.",
                Schema.object(["path": Schema.string("The project's full path")], required: ["path"])
            )) { arguments in
                let location = try folders.locate(arguments["path"].string ?? "")
                defer { withExtendedLifetime(location) {} }
                let url = location.url
                guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw ToolError("There's nothing at \(url.path(percentEncoded: false)).") }
                if let open = Self.documents.first(where: { $0.fileURL?.isSameFile(as: url) == true }) {
                    open.showWindows()
                    return Self.summary(of: open)
                }
                let (opened, wasOpen) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                guard let document = opened as? ProjectDocument else { throw ToolError("That isn't a Montage project.") }
                if !wasOpen { document.folderAccess = location.access }
                return Self.summary(of: document)
            },

            tool(ToolDefinition(
                "save_project", "Save Project", .edit, "Save a project, or save an unsaved one for the first time.",
                Schema.object(["path": Schema.string("Where to save a project that hasn't been saved before, in an allowed folder")])
            ).adding(Self.project)) { arguments in
                let document = try Self.editableDocument(arguments)
                if let url = document.fileURL {
                    guard arguments["path"].isNull else {
                        throw ToolError("The project is already saved, at \(url.path(percentEncoded: false)). Leave out path to save it there.")
                    }
                    try await document.saveWhenIdle(to: url, ofType: document.fileType ?? UTType.montageProject.identifier, for: .saveOperation)
                } else {
                    guard let path = arguments["path"].string else {
                        throw ToolError("The project hasn't been saved before, so it needs a path in an allowed folder.")
                    }
                    try await Self.save(document, to: projectFile(at: path))
                }
                return Self.summary(of: document)
            },

            tool(ToolDefinition(
                "list_folder", "List Folder", .read, "List the folders the user has allowed, or what's in one of them.",
                Schema.object(["path": Schema.string("A folder's full path. Left out, the allowed folders are listed")])
            )) { arguments in
                guard let path = arguments["path"].string else {
                    return ["allowed_folders": .array(folders.folders.map { .string($0.path) })]
                }
                let location = try folders.locate(path)
                defer { withExtendedLifetime(location) {} }
                return try await Self.contents(of: location.url)
            },

            tool(ToolDefinition(
                "import_media", "Import Media", .edit,
                "Bring video, audio and image files from an allowed folder into the project's library. Use add_clips to put them on the timeline.",
                Schema.object(["paths": Schema.array(Schema.string(), "The files' full paths", minimum: 1, maximum: 200)], required: ["paths"])
            ).adding(Self.project)) { arguments in
                let document = try Self.document(arguments)
                try document.checkFreeToEdit()
                let locations = try folders.locate(arguments["paths"].strings)
                defer { withExtendedLifetime(locations) {} }
                let (items, failures) = try await document.importer.prepareFiles(locations.map(\.url))
                guard !items.isEmpty else {
                    throw ToolError("Nothing was imported. " + failures.map { "\($0.name): \($0.message)" }.joined(separator: " "))
                }
                do {
                    // The files may have taken a while, and the user carried on, or the agent gone, meanwhile.
                    try await StepUnfinished.retrying {
                        guard !MCPServerManager.shared.isReadOnly else { throw ToolError.readOnly(in: "Montage") }
                        guard Self.documents.contains(document) else { throw ToolError("The project has been closed.") }
                        try Self.checkNoDialog()
                        try document.checkFreeToEdit()
                        try document.endUserChanges()
                        try document.asOneUndoStep { document.editor.addMedia(items) }
                    }
                } catch {
                    document.importer.discard(items)
                    throw error
                }
                var result: JSON = ["media": .array(items.map { document.editor.project.summary(of: $0) })]
                if !failures.isEmpty {
                    result = result.merging(["failed": .array(failures.map { ["name": .string($0.name), "reason": .string($0.message)] })])
                }
                return result
            },

            tool(ToolDefinition(
                "undo", "Undo", .edit, "Take back the last change to a project, whoever made it."
            ).adding(Self.project)) { try Self.step(back: true, $0) },

            tool(ToolDefinition(
                "redo", "Redo", .edit, "Put back the last change that was undone."
            ).adding(Self.project)) { try Self.step(back: false, $0) },
        ]
    }

    @concurrent
    private nonisolated static func contents(of url: URL) async throws -> JSON {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let entries = files.prefix(500).map { file -> JSON in
            var entry: [String: JSON] = ["name": .string(file.lastPathComponent)]
            let values = try? file.resourceValues(forKeys: keys)
            if values?.isDirectory == true, values?.isPackage != true {
                entry["folder"] = true
            } else if let size = values?.fileSize {
                entry["bytes"] = .number(Double(size))
            }
            return .object(entry)
        }
        var result: [String: JSON] = ["entries": .array(entries)]
        if files.count > entries.count { result["not_listed"] = .number(Double(files.count - entries.count)) }
        return .object(result)
    }

    private static func step(back: Bool, _ arguments: JSON) throws -> JSON {
        let document = try editableDocument(arguments)
        guard let manager = document.undoManager, back ? manager.canUndo : manager.canRedo else {
            throw ToolError(back ? "There's nothing to undo." : "There's nothing to redo.")
        }
        let name = back ? manager.undoActionName : manager.redoActionName
        try manager.step(back: back)
        return [back ? "undone" : "redone": .string(name), "duration": JSON(seconds: document.editor.project.duration.seconds)]
    }

    private func projectFile(at path: String) throws -> MCPFolders.Location {
        try newFile(at: path, extension: UTType.montageProject.preferredFilenameExtension ?? "montage", overwriting: false)
    }

    private func newFile(at path: String, extension fileExtension: String, overwriting: Bool) throws -> MCPFolders.Location {
        // Before it's looked for, as what's there under the whole name may be a symlink.
        let given = path as NSString
        let isNamed = given.pathExtension.lowercased() == fileExtension
        let location = try folders.locate(isNamed ? path : given.appendingPathExtension(fileExtension) ?? path)
        let url = location.url
        let projectExtension = UTType.montageProject.preferredFilenameExtension ?? "montage"
        guard !FilePath.isInsidePackage(url.path(percentEncoded: false), extension: projectExtension) else {
            throw ToolError("\(url.path(percentEncoded: false)) is inside a Montage project. Choose a folder outside it.")
        }
        var isDirectory: ObjCBool = false
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ToolError("There's no folder at \(folder).")
        }
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) {
            guard overwriting, !isDirectory.boolValue else {
                throw ToolError("There's already something at \(url.path(percentEncoded: false)). Choose another name.")
            }
            guard !Self.mediaFiles.contains(where: { $0.isSameFile(as: url) }) else {
                throw ToolError("\(url.path(percentEncoded: false)) is media a project uses, so it can't be replaced. Choose another name.")
            }
        }
        return location
    }

    /// The files of the media in the open projects and in those being exported.
    private static var mediaFiles: [URL] {
        documents.flatMap { $0.editor.project.mediaFiles(resolver: $0.editor.mediaResolver) } + ExportHolds.shared.mediaFiles
    }

    private static func save(_ document: ProjectDocument, to location: MCPFolders.Location) async throws {
        try await saves.reserving(location.url.path(percentEncoded: false)) {
            try await document.saveWhenIdle(to: location.url, ofType: UTType.montageProject.identifier, for: .saveAsOperation)
        }
        document.folderAccess = location.access
    }

    // MARK: - Looking

    private static let frameSize = Schema.integer("The longer side of each picture, in pixels (default 768)", 64...2048)

    private var viewTools: [Tool] {
        [
            Tool(definition: ToolDefinition(
                "view_timeline", "View Timeline", .read,
                "See the finished picture at one or more times, with every layer, effect and caption, as an export would have it.",
                Schema.object([
                    "times": Schema.array(Schema.number(nil, 0...360_000), "Seconds on the timeline", minimum: 1, maximum: 12), "size": Self.frameSize,
                ], required: ["times"])
            ).adding(Self.project)) { arguments in
                let (makeSource, times, access) = try await MainActor.run {
                    let document = try Self.document(arguments)
                    let editor = document.editor
                    let project = editor.project
                    guard editor.canExport else { throw ToolError("The timeline is empty.") }
                    let last = max(project.duration - project.settings.frameDuration, .zero)
                    let times = (arguments["times"].array ?? []).compactMap(\.double).map { min(project.frames.snapped(CMTime(mediaSeconds: $0)), last) }
                    return (editor.makeRenderSource(), times, document.folderAccess)
                }
                defer { withExtendedLifetime((makeSource, access)) {} }
                let source = try await makeSource(RenderContext())
                guard let frames = try await FrameImages.frames(of: source, at: times, fitting: arguments["size"].int ?? 768) else {
                    throw ToolError("The timeline only has sound.")
                }
                return Self.pictures(frames, at: times)
            },

            Tool(definition: ToolDefinition(
                "view_media", "View Media", .read,
                "See frames of a video or an image in the library, to choose which parts to use.",
                Schema.object([
                    "media_id": Schema.string("The media's ID, from get_project"),
                    "times": Schema.array(Schema.number(nil, 0...360_000), "Seconds into the video. Left out, six spread through it", maximum: 12),
                    "size": Self.frameSize,
                ], required: ["media_id"])
            ).adding(Self.project)) { arguments in
                let (item, url, resolver, access) = try await MainActor.run {
                    let document = try Self.document(arguments)
                    let editor = document.editor
                    let item = try editor.project.findMedia(arguments["media_id"])
                    guard item.kind != .audio else { throw ToolError("\"\(item.name)\" is sound, so there's nothing to see.") }
                    guard let url = editor.mediaResolver.url(for: item) else { throw ToolError("The file of \"\(item.name)\" is missing.") }
                    return (item, url, editor.mediaResolver, document.folderAccess)
                }
                // The resolver keeps its own access to media outside the project, and media not saved yet.
                defer { withExtendedLifetime((resolver, access)) {} }
                let duration = item.metadata.duration.seconds
                var times = (arguments["times"].array ?? []).compactMap(\.double)
                if item.kind == .image { times = [0] } else if times.isEmpty { times = (0..<6).map { duration * (Double($0) + 0.5) / 6 } }
                if let late = times.first(where: { $0 >= duration }), item.kind == .video {
                    throw ToolError("\"\(item.name)\" is \(JSON(seconds: duration).text) seconds long, so it has no frame at \(JSON(seconds: late).text).")
                }
                let moments = times.map { CMTime(mediaSeconds: $0) }
                let frames = try await FrameImages.frames(ofMediaAt: url, kind: item.kind, at: moments, fitting: arguments["size"].int ?? 768)
                return Self.pictures(frames, at: moments)
            },
        ]
    }

    private nonisolated static func pictures(_ frames: [Data], at times: [CMTime]) -> [ToolContent] {
        zip(frames, times).flatMap { [.text("At \(JSON(seconds: $1.seconds).text) seconds:"), .image($0, mimeType: "image/jpeg")] }
    }

    // MARK: - Exporting

    private var exportTools: [Tool] {
        [
            tool(ToolDefinition(
                "export_movie", "Export Movie", .edit,
                "Start exporting the timeline as a movie in an allowed folder. It carries on by itself, and list_exports says how it's going.",
                Schema.object([
                    "path": Schema.string("The movie's full path"),
                    "format": Schema.choice(ExportFormat.allCases.map(\.rawValue), "Default mp4"),
                    "codec": Schema.choice(ExportVideoCodec.allCases.map(\.rawValue), "h264 or hevc for mp4, motionJPEG or h264 for avi"),
                    "quality": Schema.choice(ExportQuality.allCases.map(\.rawValue), "Default high"),
                    "short_side": Schema.integer("Scale the frame so its shorter side is this many pixels, such as 1080. Left out, the project's size", 64...4320),
                    "frame_rate": Schema.integer("Frames a second. Left out, the project's own", 1...120),
                    "captions": Schema.choice(ExportCaptions.allCases.map(\.rawValue), "burnedIn (default) draws them, track adds subtitles to an mp4"),
                    "start": Schema.number("Export from here, in seconds on the timeline", 0...360_000),
                    "end": Schema.number("Export to here, in seconds on the timeline", 0...360_000),
                    "overwrite": Schema.boolean("Replace a movie already there (default false)"),
                ], required: ["path"])
            ).adding(Self.project)) { try await export($0) },

            tool(ToolDefinition(
                "list_exports", "List Exports", .read, "How each export since the app opened is going, the latest last."
            )) { _ in
                ["exports": .array(ExportCenter.queue.jobs.map(Self.summary(of:)))]
            },

            tool(ToolDefinition(
                "cancel_export", "Cancel Export", .destructive, "Stop an export that's waiting or under way.",
                Schema.object(["export_id": Schema.string("The export's ID, from list_exports")], required: ["export_id"])
            )) { arguments in
                let jobs = ExportCenter.queue.jobs
                guard let id = UUID.find(arguments["export_id"].string ?? "", in: jobs.map(\.id)), let job = jobs.first(where: { $0.id == id }) else {
                    throw ToolError("There's no export \(arguments["export_id"].string ?? "").")
                }
                guard job.state.isActive else { throw ToolError("That export is already over.") }
                ExportCenter.queue.cancel(job)
                return ["cancelled": true]
            },
        ]
    }

    private func export(_ arguments: JSON) async throws -> JSON {
        let document = try Self.editableDocument(arguments)
        let editor = document.editor
        guard editor.canExport else { throw ToolError("The timeline is empty.") }
        let format = arguments["format"].string.flatMap(ExportFormat.init(rawValue:)) ?? .mp4
        let codec = arguments["codec"].string.flatMap(ExportVideoCodec.init(rawValue:))
        if let codec, !format.videoCodecs.contains(codec) {
            throw ToolError("\(format.rawValue) can't hold \(codec.rawValue). Use: \(format.videoCodecs.map(\.rawValue).joined(separator: ", ")).")
        }
        let captions = arguments["captions"].string.flatMap(ExportCaptions.init(rawValue:)) ?? .burnedIn
        guard format.captionChoices.contains(captions) else { throw ToolError("Only an mp4 can hold a caption track.") }
        guard ExportCenter.queue.exporter.supports(format) else { throw ToolError("This Mac can't export \(format.rawValue).") }

        var settings = ExportSettings(format: format, codec: codec, captions: captions).starting(for: editor.project.settings)
        // An HDR project starts from HEVC, unless another codec was asked for.
        if let codec { settings.codec = codec }
        if let quality = arguments["quality"].string.flatMap(ExportQuality.init(rawValue:)) { settings.quality = quality }
        if let side = arguments["short_side"].int {
            settings.resolution = try EditTool.exportResolution(shortSide: side, of: editor.project.settings)
        }
        if let rate = arguments["frame_rate"].int { settings.frameRate = .fps(rate) }

        var range: CMTimeRange?
        if !arguments["start"].isNull || !arguments["end"].isNull {
            let end = min(arguments["end"].double ?? .infinity, editor.project.duration.seconds)
            range = try EditTool.timeRange(["start": .number(arguments["start"].double ?? 0), "end": .number(end)], in: editor.project)
        }
        let overwrites = arguments["overwrite"].bool ?? false
        let path = arguments["path"].string ?? ""
        let destination = try newFile(at: path, extension: format.fileExtension, overwriting: overwrites).url
        let makeSource = editor.makeRenderSource(range: range)
        try Task.checkCancellation()
        let job = ExportCenter.queue.enqueue(
            title: destination.deletingPathExtension().lastPathComponent, settings: settings,
            delivery: .deliver { file in
                // Something may have been put there while it rendered.
                let destination = try newFile(at: path, extension: format.fileExtension, overwriting: overwrites)
                defer { withExtendedLifetime(destination) {} }
                try await ExportSavePanel.moveFile(at: file, to: destination.url)
            }, makeSource: makeSource
        )
        ExportHolds.shared.tie(ExportHolds.shared.begin(document, access: document.folderAccess), to: job)
        ExportsWindowController.shared.window?.orderFront(nil)
        let leftOut = await editor.exportOmissionMessage(range: range)
        var result = Self.summary(of: job).merging(["path": .string(destination.path(percentEncoded: false))])
        if let leftOut { result = result.merging(["warning": .string(leftOut)]) }
        return result
    }

    private static func summary(of job: ExportJob) -> JSON {
        var members: [String: JSON] = ["export_id": JSON(id: job.id), "name": .string(job.fileName)]
        switch job.state {
        case .queued: members["state"] = "waiting"
        case .rendering:
            members["state"] = "rendering"
            members["progress"] = .number((job.progress * 100).rounded() / 100)
            if let seconds = job.estimatedTimeRemaining { members["seconds_left"] = .number(seconds.rounded()) }
        case .delivering: members["state"] = "saving"
        case .readyToSave, .finished: members["state"] = "finished"
        case .cancelled: members["state"] = "cancelled"
        case .failed(let reason):
            members["state"] = "failed"
            members["reason"] = .string(reason)
        }
        return .object(members)
    }
}
