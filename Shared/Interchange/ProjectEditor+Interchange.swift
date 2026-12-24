import Foundation
import MontageEngine
import MontageFormats

/// Projects to and from other editors.
extension ProjectEditor {
    /// Whether importing a project would replace anything: a library or a
    /// timeline with something in it.
    var hasContent: Bool {
        !project.media.isEmpty || project.tracks.contains { !$0.clips.isEmpty }
    }

    /// Puts an imported project in place of this one, as one undo step.
    func replaceContents(with imported: Project) {
        perform(String(localized: "Action.ImportProject")) { $0 = imported }
    }

    /// Writes the timeline for another editor to a new file, and says what
    /// it couldn't write as it is.
    func writeTimeline(as format: TimelineFormat, named name: String, to url: URL) async throws -> ExportReport {
        try await Self.write(project, as: format, named: name, mediaResolver: mediaResolver, to: url)
    }

    @concurrent
    private nonisolated static func write(
        _ project: Project, as format: TimelineFormat, named name: String, mediaResolver: MediaResolver, to url: URL
    ) async throws -> ExportReport {
        let data: Data? = switch format {
        case .fcpxml: ProjectInterchange.fcpxml(for: project, named: name, mediaResolver: mediaResolver)
        case .xmeml: ProjectInterchange.xmeml(for: project, named: name, mediaResolver: mediaResolver)
        case .edl: ProjectInterchange.edl(for: project, named: name, mediaResolver: mediaResolver)
        case .otio: ProjectInterchange.otio(for: project, named: name, mediaResolver: mediaResolver)
        case .otioz: nil
        }
        if let data {
            try data.write(to: url, options: .atomic)
        } else {
            try await ProjectInterchange.writeOTIOBundle(for: project, named: name, mediaResolver: mediaResolver, to: url)
        }
        return ProjectInterchange.exportReport(for: project, as: format.reported, mediaResolver: mediaResolver)
    }

    /// A new file for an export to be written to before it goes where the
    /// user chooses, in a folder of its own.
    static func temporaryTimelineFile(named name: String, format: TimelineFormat) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Timeline-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = name.replacingOccurrences(of: "/", with: "-")
        return folder.appending(path: "\(name).\(format.fileExtension)")
    }
}
