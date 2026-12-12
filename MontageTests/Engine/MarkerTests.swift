import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

/// Seconds.
private func s(_ seconds: Int64) -> CMTime {
    CMTime(value: seconds, timescale: 1)
}

struct MarkerTests {
    @Test func keepsMarkersInOrderOnePerTime() {
        var project = Project()
        let late = project.addMarker(at: s(5))
        project.addMarker(at: s(1))
        #expect(project.addMarker(at: s(5)) == late)
        #expect(project.markers.map(\.time) == [s(1), s(5)])
        project.removeMarkers([late])
        #expect(project.markers.map(\.time) == [s(1)])
    }

    @Test func projectsWithoutMarkersStillOpen() throws {
        let json = #"{"formatVersion": 1}"#
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.markers.isEmpty)
        var marked = Project()
        marked.addMarker(at: CMTime(value: 1001, timescale: 30000), name: "Here")
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(marked))
        #expect(decoded.markers == marked.markers)
    }
}

struct MarkerEditingTests {
    @Test func renamesRecoloursAndMovesMarkers() throws {
        var project = Project()
        let first = project.addMarker(at: s(1))
        let second = project.addMarker(at: s(3))
        project.renameMarker(first, to: "  Intro ")
        project.setMarkerColor(first, .green)
        project.moveMarker(first, to: s(5))
        #expect(project.markers.map(\.id) == [second, first])
        #expect(project.marker(id: first)?.name == "Intro")
        #expect(project.marker(id: first)?.color == .green)
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.markers == project.markers)
    }

    @Test func movingOntoAnotherMarkerStopsAFrameShort() {
        var project = Project()
        let first = project.addMarker(at: s(1))
        project.addMarker(at: s(3))
        project.moveMarker(first, to: s(3))
        #expect(project.marker(id: first)?.time == s(3) - project.settings.frameDuration)
    }

    @Test func findsTheMarkersEitherSide() {
        var project = Project()
        project.addMarker(at: s(1))
        project.addMarker(at: s(4))
        #expect(project.marker(after: s(1))?.time == s(4))
        #expect(project.marker(before: s(4))?.time == s(1))
        #expect(project.marker(after: s(4)) == nil)
    }
}
