import CoreMedia
import Foundation

/// A point on the timeline the user has marked, to find again and to snap
/// edits to.
public struct Marker: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Where it is on the timeline.
    public var time: CMTime
    /// Empty for a marker that hasn't been named.
    public var name: String
    public var color: MarkerColor

    public init(id: UUID = UUID(), time: CMTime, name: String = "", color: MarkerColor = .orange) {
        self.id = id
        self.time = time
        self.name = name
        self.color = color
    }
}

public enum MarkerColor: String, CaseIterable, Codable, Sendable {
    case orange, red, yellow, green, blue, purple
}

extension Marker: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, time, name, color
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        time = try container.decode(CMTime.self, forKey: .time)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        color = (try? container.decodeIfPresent(MarkerColor.self, forKey: .color)) ?? .orange
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(time, forKey: .time)
        try container.encode(name, forKey: .name)
        if color != .orange { try container.encode(color, forKey: .color) }
    }
}

extension Project {
    /// Marks a time on the timeline. A time already marked keeps its marker,
    /// whose ID is returned.
    @discardableResult
    public mutating func addMarker(at time: CMTime, name: String = "") -> Marker.ID {
        if let existing = markers.first(where: { $0.time == time }) { return existing.id }
        let marker = Marker(time: time, name: name)
        let index = markers.firstIndex { $0.time > time } ?? markers.endIndex
        markers.insert(marker, at: index)
        return marker.id
    }

    public mutating func removeMarkers(_ ids: Set<Marker.ID>) {
        markers.removeAll { ids.contains($0.id) }
    }

    public func marker(id: Marker.ID) -> Marker? {
        markers.first { $0.id == id }
    }

    public mutating func renameMarker(_ id: Marker.ID, to name: String) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        markers[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func setMarkerColor(_ id: Marker.ID, _ color: MarkerColor) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        markers[index].color = color
    }

    /// Moves a marker to a time, on the frame grid and not before the
    /// start, keeping the markers in order. A marker already at that time
    /// stays, and the moved one stops a frame short of it.
    public mutating func moveMarker(_ id: Marker.ID, to time: CMTime) {
        guard let index = markers.firstIndex(where: { $0.id == id }) else { return }
        var marker = markers.remove(at: index)
        var time = max(.zero, frames.nearest(time))
        let taken = Set(markers.map(\.time))
        if taken.contains(time) {
            let earlier = time - settings.frameDuration
            let later = time + settings.frameDuration
            time = marker.time < time && earlier >= .zero && !taken.contains(earlier) ? earlier : later
        }
        marker.time = time
        let insertion = markers.firstIndex { $0.time > time } ?? markers.endIndex
        markers.insert(marker, at: insertion)
    }

    /// The first marker after a time.
    public func marker(after time: CMTime) -> Marker? {
        markers.first { $0.time > time }
    }

    /// The last marker before a time.
    public func marker(before time: CMTime) -> Marker? {
        markers.last { $0.time < time }
    }
}
