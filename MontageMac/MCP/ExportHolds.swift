import Foundation
import MontageEngine
import MontageFormats

/// Keeps what each export reads within reach, and safe from being replaced, though its project may have changed or closed.
@MainActor
final class ExportHolds: ExportQueueObserver {
    static let shared = ExportHolds()

    private struct Hold {
        var documentID: UUID
        var project: Project
        var resolver: MediaResolver
        var access: [MCPFolders.Access]
    }

    private var holds: [UUID: Hold] = [:]
    private var jobs: [ExportJob.ID: UUID] = [:]

    private init() { ExportCenter.queue.observers.append(self) }

    /// The files of the media being exported.
    var mediaFiles: [URL] {
        holds.values.flatMap { $0.project.mediaFiles(resolver: $0.resolver) }
    }

    /// Holds on to a project's media as it is now, for an export about to be queued: until it's let go of, or the job it's then tied to is over.
    /// `access` is for a document that may have closed since it was asked for.
    func begin(_ document: ProjectDocument, access: MCPFolders.Access?) -> UUID {
        let id = UUID()
        holds[id] = Hold(
            documentID: document.id, project: document.editor.project, resolver: document.editor.mediaResolver, access: [access].compactMap(\.self)
        )
        return id
    }

    func end(_ hold: UUID) { holds[hold] = nil }

    func tie(_ hold: UUID, to job: ExportJob) { jobs[job.id] = hold }

    /// Saved since, a project's media is read from where it was saved.
    func add(_ access: MCPFolders.Access, forDocument id: UUID) {
        for (key, hold) in holds where hold.documentID == id { holds[key]?.access.append(access) }
    }

    func exportWillStart(_ job: ExportJob) {}
    func exportDidProgress(_ job: ExportJob) {}

    func exportDidEnd(_ job: ExportJob) {
        if let hold = jobs.removeValue(forKey: job.id) { end(hold) }
    }
}
