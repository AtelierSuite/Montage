import CoreMedia
import Foundation
import MontageEngine

extension ProjectEditor {
    /// Whether there's anything to export: a timeline with clips on it.
    var canExport: Bool {
        !project.tracks.allSatisfy { $0.clips.isEmpty }
    }

    /// What an export of the project as it is now renders: the composition
    /// preview plays, built from a snapshot of the project, so edits made
    /// while it waits or renders don't change it.
    func makeRenderSource(range: CMTimeRange? = nil) -> @Sendable (RenderContext) async throws -> RenderSource {
        let project = project, resolver = mediaResolver, derivedMedia = derivedMedia
        return { context in
            // Mono media that's panned plays from a stereo copy, made now if
            // it hasn't been yet.
            await derivedMedia.makeAll(.stereoAudio, neededIn: project, resolver: resolver)
            let hasReversed = await derivedMedia.makeReversedCopies(neededIn: project, resolver: resolver)
            try Task.checkCancellation()
            guard hasReversed else { throw ExportError.reverseFailed }
            var shown = project
            shown.captions.isHidden = context.captions != .burnedIn
            if !context.allowsHDR { shown.settings.colorSpace = .rec709 }
            var builder = CompositionBuilder.forExport(project: shown, mediaResolver: resolver.findingDerivedMedia(in: derivedMedia.store))
            // On the CPU when the GPU may go, such as an iOS export kept going
            // in the background.
            builder.usesGPU = context.allowsGPU
            let built = try await builder.build()
            guard !built.isEmpty else { throw ExportError.nothingToExport }
            var source = RenderSource(built)
            if context.captions == .track { source.subtitles = project.captions.captions }
            if let range, let full = source.timeRange {
                source.timeRange = range.intersection(full)
            }
            return source
        }
    }

    /// What to tell the user an export of the project as it is, or of
    /// `range` of it, would leave out, or nil if nothing.
    func exportOmissionMessage(range: CMTimeRange? = nil) async -> String? {
        let project = project
        guard var skipped = try? await CompositionBuilder.clipsLeftOutOfExport(of: project, mediaResolver: mediaResolver) else { return nil }
        if let range {
            skipped = skipped.filter { project.clip(id: $0.clipID)?.clip.timelineRange.intersection(range).duration ?? .zero > .zero }
        }
        guard !skipped.isEmpty else { return nil }
        let counts = Dictionary(grouping: skipped) { clip -> String in
            switch clip.reason {
            case .mediaNotInProject, .fileNotFound, .unreadable: "Export.LeftOut.Missing"
            case .outsideMedia: "Export.LeftOut.OutsideMedia"
            case .tooManyLayers: "Export.LeftOut.TooManyLayers"
            case .noUsableTrack: "Export.LeftOut.NoUsableTrack"
            }
        }.mapValues(\.count)
        let order = ["Export.LeftOut.Missing", "Export.LeftOut.OutsideMedia", "Export.LeftOut.TooManyLayers", "Export.LeftOut.NoUsableTrack"]
        let lines = order.compactMap { key in
            counts[key].map { String(format: String(localized: String.LocalizationValue(key)), $0) }
        }
        return (lines + [String(localized: "Export.LeftOut.Footer")]).joined(separator: "\n")
    }
}
