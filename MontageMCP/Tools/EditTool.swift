import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine

/// A tool that changes a project: all of the change, or, throwing, none of it.
struct EditTool: Sendable {
    var definition: ToolDefinition
    /// The string catalogue's name for the undo step.
    var actionName: String
    var apply: @Sendable (JSON, inout Project) throws -> JSON

    static let all: [EditTool] = clipTools + layerTools + timelineTools + libraryTools
}

/// IDs are given to agents by their first eight digits, which are quicker to read and repeat.
extension UUID {
    var short: String { String(uuidString.prefix(8)).lowercased() }

    static func find(_ given: String, in ids: some Sequence<UUID>) -> UUID? {
        let given = given.lowercased()
        guard given.count >= 8 else { return nil }
        let found = ids.filter { $0.uuidString.lowercased().hasPrefix(given) }
        return found.count == 1 ? found[0] : nil
    }
}

extension JSON {
    init(id: UUID) { self = .string(id.short) }
    init(ids: some Sequence<UUID>) { self = .array(ids.map(JSON.init(id:))) }

    var strings: [String] { (array ?? []).compactMap(\.string) }
}

extension CMTime {
    /// A time in media, finer than any frame rate's grid.
    init(mediaSeconds seconds: Double) {
        self.init(seconds: seconds, preferredTimescale: 90_000)
    }
}

extension Project {
    func time(_ seconds: Double) -> CMTime {
        frames.nearest(CMTime(mediaSeconds: max(seconds, 0)))
    }

    /// A length in whole frames, never less than one.
    func length(_ seconds: Double) -> CMTime {
        max(time(seconds), minimumClipDuration)
    }

    func findClip(_ given: JSON) throws -> (trackIndex: Int, clip: Clip) {
        let text = given.string ?? ""
        guard let id = UUID.find(text, in: tracks.flatMap(\.clips).map(\.id)), let found = location(of: id) else {
            throw ToolError("There's no clip \(text) on the timeline. get_project lists the clips.")
        }
        return found
    }

    func findUnlockedClip(_ given: JSON) throws -> (trackIndex: Int, clip: Clip) {
        let found = try findClip(given)
        guard !tracks[found.trackIndex].isLocked else {
            throw ToolError("Clip \(found.clip.id.short) is on a locked track. Unlock it with update_track first, if the user agrees.")
        }
        return found
    }

    /// The clips and those linked to them, none of them locked.
    func findClips(_ given: JSON) throws -> Set<Clip.ID> {
        let ids = Set(try (given.array ?? []).map { try findUnlockedClip($0).clip.id })
        return includingLinked(ids).filter { !isClipLocked($0) }
    }

    func findTrack(_ given: JSON) throws -> Int {
        let text = given.string ?? ""
        guard let id = UUID.find(text, in: tracks.map(\.id)), let index = trackIndex(id: id) else {
            throw ToolError("There's no track \(text). get_project lists the tracks.")
        }
        return index
    }

    func findMedia(_ given: JSON) throws -> MediaItem {
        let text = given.string ?? ""
        guard let id = UUID.find(text, in: media.map(\.id)), let item = mediaItem(id: id) else {
            throw ToolError("There's no media \(text) in the library. get_project lists the media, and import_media adds more.")
        }
        return item
    }

    /// Puts a clip on a track that has room for it, or says what's in the way.
    mutating func place(_ clip: Clip, onTrackAt index: Int) throws {
        guard !tracks[index].isLocked else { throw ToolError("Track \(tracks[index].id.short) is locked.") }
        if let other = tracks[index].clips(overlapping: clip.timelineRange).first {
            let range = other.timelineRange
            throw ToolError(
                "Clip \(other.id.short) is already on track \(tracks[index].id.short) "
                    + "from \(JSON(seconds: range.start.seconds).text) to \(JSON(seconds: range.end.seconds).text) seconds. "
                    + "Choose another time or track, or leave out track_id to use one with room."
            )
        }
        tracks[index].insert(clip)
    }

    mutating func placeWithRoom(_ clip: Clip, kind: Track.Kind) {
        let index = tracks.firstIndex { $0.kind == kind && !$0.isLocked && $0.clips(overlapping: clip.timelineRange).isEmpty }
        tracks[index ?? insertTrack(of: kind)].insert(clip)
    }
}

extension RGBAColor {
    init(hex: String) throws {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard [6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else {
            throw ToolError("\"\(hex)\" isn't a colour. Use #RRGGBB or #RRGGBBAA.")
        }
        let bits = digits.count == 8 ? value : value << 8 | 0xFF
        func channel(_ shift: UInt32) -> Double { Double(bits >> shift & 0xFF) / 255 }
        self.init(red: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }

    var hex: String {
        "#" + (alpha < 1 ? [red, green, blue, alpha] : [red, green, blue]).map {
            let digits = String(Int(($0.isFinite ? min(max($0, 0), 1) * 255 : 0).rounded()), radix: 16, uppercase: true)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }
}
