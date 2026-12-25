import CoreMedia
import Foundation
@testable import MontageEngine
import Testing

struct EditToolTests {
    /// Runs a tool as the server does: arguments checked first, and the project left alone if it throws.
    @discardableResult
    private func run(_ name: String, _ arguments: JSON, on project: inout Project) throws -> JSON {
        let tool = try #require(EditTool.all.first { $0.definition.name == name })
        try Schema.check(arguments, against: tool.definition.input)
        var copy = project
        let result = try tool.apply(arguments, &copy)
        project = copy
        return result
    }

    private func spans(_ project: Project, track: Int = 0) -> [[Double]] {
        project.tracks[track].clips.map { [$0.timelineStart.seconds, $0.timelineRange.end.seconds] }
    }

    @Test func everyToolIsNamedOnceAndSaysWhatItDoes() {
        let names = EditTool.all.map(\.definition.name)
        #expect(Set(names).count == names.count)
        for tool in EditTool.all {
            #expect(!tool.definition.description.isEmpty)
            #expect(tool.definition.input["type"] == "object")
            let properties = Set((tool.definition.input["properties"].object ?? [:]).keys)
            #expect(Set(tool.definition.input["required"].strings).isSubset(of: properties))
            #expect(tool.definition.access != .read)
        }
    }

    @Test func idsAreFoundByTheirFirstDigits() throws {
        let one = try #require(UUID(uuidString: "ABCDEF01-0000-0000-0000-000000000001"))
        let two = try #require(UUID(uuidString: "ABCDEF01-0000-0000-0000-000000000002"))
        #expect(one.short == "abcdef01")
        #expect(UUID.find("ABCDEF01", in: [one]) == one)
        #expect(UUID.find("abcdef01", in: [one, two]) == nil)
        #expect(UUID.find(two.uuidString, in: [one, two]) == two)
        #expect(UUID.find("abcd", in: [one]) == nil)
    }

    // MARK: - Clips

    @Test func addsClipsOneAfterAnother() throws {
        var fixture = TimelineFixture()
        let video = JSON(id: fixture.video.id)
        let result = try run("add_clips", ["clips": [
            ["media_id": video, "source_start": 2, "duration": 3], ["media_id": video], ["media_id": JSON(id: fixture.image.id)],
        ]], on: &fixture.project)
        #expect(spans(fixture.project) == [[0, 3], [3, 13], [13, 18]])
        #expect(fixture.clips[0].sourceRange.start.seconds == 2)
        #expect(result["clips"].array?.count == 3)
        #expect(result["clips"].array?[0]["id"] == JSON(id: fixture.id(0)))
    }

    @Test func addsAClipAboveOneInTheWay() throws {
        var fixture = TimelineFixture([(0, 0, 5)])
        let track = JSON(id: fixture.project.tracks[0].id)
        let clip: [String: JSON] = ["media_id": JSON(id: fixture.video.id), "start": 2, "duration": 1]
        #expect(throws: ToolError.self) {
            try run("add_clips", ["clips": [.object(clip.merging(["track_id": track]) { $1 })]], on: &fixture.project)
        }
        #expect(fixture.project.tracks.count == 1)
        try run("add_clips", ["clips": [.object(clip)]], on: &fixture.project)
        #expect(fixture.project.tracks.count == 2)
        #expect(fixture.project.tracks[1].kind == .video)
        #expect(fixture.project.tracks[1].clips.map { [$0.timelineRange.start.seconds, $0.timelineRange.duration.seconds] } == [[2, 1]])
        #expect(spans(fixture.project) == [[0, 5]])
    }

    @Test func refusesHugeExports() throws {
        var settings = ProjectSettings()
        settings.renderSize = CGSize(width: 8192, height: 16)
        #expect(throws: ToolError.self) { try EditTool.exportResolution(shortSide: 4320, of: settings) }
        settings.renderSize = CGSize(width: 1920, height: 1080)
        #expect(try EditTool.exportResolution(shortSide: 4320, of: settings) == .shortSide(4320))
    }

    @Test func refusesMoreThanTheMediaHas() {
        var fixture = TimelineFixture()
        let before = fixture.project
        let video = JSON(id: fixture.video.id)
        for clip: JSON in [["media_id": video, "source_start": 10], ["media_id": video, "duration": 11], ["media_id": "00000000"]] {
            #expect(throws: ToolError.self) {
                try run("add_clips", ["clips": [["media_id": video], clip]], on: &fixture.project)
            }
        }
        #expect(fixture.project == before)
    }

    @Test func changesHowAClipLooksAndSounds() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        let result = try run("update_clips", ["clips": [[
            "clip_id": JSON(id: fixture.id(0)), "opacity": 0.5, "x": 0.25, "scale": 2, "volume": 0.3, "fade_in": 1,
            "color": ["saturation": 0], "crop": ["left": 0.1],
        ]]], on: &fixture.project)
        let clip = fixture.clips[0]
        #expect(clip.opacity.value == 0.5)
        #expect(clip.transform.position.value == CGPoint(x: 0.25, y: 0.5))
        #expect(clip.transform.scale.value == 2)
        #expect(clip.volume.value == 0.3)
        #expect(clip.audioFadeIn.seconds == 1)
        #expect(clip.crop.left.value == 0.1)
        let summary = try #require(result["clips"].array?.first)
        #expect(summary["opacity"] == 0.5)
        #expect(summary["effects"] == [["kind": "color", "saturation": 0]])
        try run("update_clips", ["clips": [["clip_id": JSON(id: fixture.id(0)), "color": ["exposure": 1]]]], on: &fixture.project)
        #expect(fixture.clips[0].effects.count == 1)
    }

    @Test func aFasterClipIsShorter() throws {
        var fixture = TimelineFixture([(0, 0, 4), (4, 4, 2)])
        try run("update_clips", ["clips": [["clip_id": JSON(id: fixture.id(0)), "speed": 2]], "ripple": true], on: &fixture.project)
        #expect(spans(fixture.project) == [[0, 2], [2, 4]])
    }

    @Test func refusesSettingsAClipDoesNotHave() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        #expect(throws: ToolError.self) {
            try run("update_clips", ["clips": [["clip_id": JSON(id: fixture.id(0)), "text": "Hi"]]], on: &fixture.project)
        }
        let added = try run("add_text", ["text": "Hi", "start": 1], on: &fixture.project)
        let id = try #require(added["clips"].array?.first?["id"])
        #expect(throws: ToolError.self) {
            try run("update_clips", ["clips": [["clip_id": id, "volume": 1]]], on: &fixture.project)
        }
    }

    @Test func animatesASetting() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        let id = JSON(id: fixture.id(0))
        let result = try run("set_keyframes", ["clip_id": id, "property": "opacity", "keyframes": [
            ["time": 2, "value": 1], ["time": 0, "value": 0, "interpolation": "easeIn"],
        ]], on: &fixture.project)
        #expect(fixture.clips[0].opacity.value(at: .zero) == 0)
        #expect(fixture.clips[0].opacity.value(at: CMTime(value: 3, timescale: 1)) == 1)
        #expect(result["clips"].array?.first?["opacity"]["keyframes"] == [
            ["time": 0, "value": 0, "interpolation": "easeIn"], ["time": 2, "value": 1, "interpolation": "linear"],
        ])
        #expect(throws: ToolError.self) {
            try run("set_keyframes", ["clip_id": id, "property": "opacity", "keyframes": [["time": 9, "value": 1]]], on: &fixture.project)
        }
        #expect(throws: ToolError.self) {
            try run("set_keyframes", ["clip_id": id, "property": "position", "keyframes": [["time": 1, "value": 1]]], on: &fixture.project)
        }
        try run("set_keyframes", ["clip_id": id, "property": "opacity", "keyframes": []], on: &fixture.project)
        #expect(!fixture.clips[0].opacity.isAnimated)
    }

    @Test func movesTrimsSplitsAndDeletes() throws {
        var fixture = TimelineFixture([(0, 0, 4), (4, 4, 4)])
        try run("move_clips", ["clip_ids": [JSON(id: fixture.id(1))], "start": 6], on: &fixture.project)
        #expect(spans(fixture.project) == [[0, 4], [6, 10]])
        try run("trim_clip", ["clip_id": JSON(id: fixture.id(0)), "start": 1, "end": 3], on: &fixture.project)
        #expect(spans(fixture.project) == [[1, 3], [6, 10]])
        try run("split_clips", ["times": [7, 8]], on: &fixture.project)
        #expect(spans(fixture.project) == [[1, 3], [6, 7], [7, 8], [8, 10]])
        try run("delete_clips", ["clip_ids": [JSON(id: fixture.id(2))], "ripple": true], on: &fixture.project)
        #expect(spans(fixture.project) == [[1, 3], [6, 7], [7, 9]])
        #expect(throws: ToolError.self) { try run("split_clips", ["times": [4]], on: &fixture.project) }
    }

    @Test func leavesLockedTracksAlone() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        let track = JSON(id: fixture.project.tracks[0].id)
        try run("update_track", ["track_id": track, "locked": true], on: &fixture.project)
        let clip = JSON(id: fixture.id(0))
        #expect(throws: ToolError.self) { try run("delete_clips", ["clip_ids": [clip]], on: &fixture.project) }
        #expect(throws: ToolError.self) { try run("delete_track", ["track_id": track], on: &fixture.project) }
        #expect(throws: ToolError.self) { try run("remove_media", ["media_ids": [JSON(id: fixture.video.id)]], on: &fixture.project) }
        #expect(throws: ToolError.self) { try run("split_clips", ["times": [2]], on: &fixture.project) }
    }

    @Test func detachesSoundIntoALinkedClip() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        let result = try run("detach_audio", ["clip_id": JSON(id: fixture.id(0))], on: &fixture.project)
        let clips = try #require(result["clips"].array)
        #expect(clips.count == 2)
        #expect(clips[0]["linked_clip_ids"] == [clips[1]["id"]])
        #expect(clips[0]["audio_detached"] == true)
        try run("delete_clips", ["clip_ids": [clips[1]["id"]]], on: &fixture.project)
        #expect(fixture.project.tracks.flatMap(\.clips).isEmpty)
    }

    @Test func putsATransitionOnACut() throws {
        var fixture = TimelineFixture([(0, 1, 3), (3, 4, 3)])
        let clip = JSON(id: fixture.id(0))
        let result = try run("set_transition", ["clip_id": clip, "kind": "wipe", "direction": "up", "duration": 0.5], on: &fixture.project)
        #expect(result["kind"] == "wipe")
        #expect(result["direction"] == "up")
        #expect(result["at"] == 3)
        #expect(fixture.project.summary()["transitions"].array?.count == 1)
        try run("set_transition", ["clip_id": clip, "kind": "none"], on: &fixture.project)
        #expect(fixture.project.transitions.isEmpty)
        #expect(throws: ToolError.self) { try run("set_transition", ["clip_id": JSON(id: fixture.id(1))], on: &fixture.project) }
    }

    // MARK: - Layers, tracks and the rest

    @Test func addsStyledTextAndShapes() throws {
        var fixture = TimelineFixture([(0, 0, 4)])
        let text = try #require(run("add_text", [
            "text": "One\nTwo", "start": 1, "duration": 2, "font_size": 90, "fill_color": "#FF000080", "stroke_color": "#0000FF", "y": 0.8,
        ], on: &fixture.project)["clips"].array?.first)
        #expect(text["text"] == "One\nTwo")
        #expect(text["font_size"] == 90)
        #expect(text["fill_color"] == "#FF000080")
        #expect(text["stroke_color"] == "#0000FF")
        #expect(text["end"] == 3)
        #expect(fixture.project.tracks.count == 2)
        let shape = try #require(run("add_shape", [
            "shape": "ellipse", "start": 0, "width": 300, "height": 200, "fill_color": "00FF00",
        ], on: &fixture.project)["clips"].array?.first)
        #expect(shape["shape"] == "ellipse")
        #expect(shape["width"] == 300)
        #expect(shape["fill_color"] == "#00FF00")
        let before = fixture.project
        #expect(throws: ToolError.self) {
            try run("add_text", ["text": "x", "start": 0, "fill_color": "red"], on: &fixture.project)
        }
        #expect(fixture.project == before)
    }

    @Test func takesOutAStretchOfTime() throws {
        var fixture = TimelineFixture([(0, 0, 6)])
        try run("delete_range", ["start": 2, "end": 3], on: &fixture.project)
        #expect(spans(fixture.project) == [[0, 2], [2, 5]])
        try run("delete_range", ["start": 1, "end": 2, "ripple": false], on: &fixture.project)
        #expect(spans(fixture.project) == [[0, 1], [2, 5]])
        #expect(throws: ToolError.self) { try run("delete_range", ["start": 3, "end": 3], on: &fixture.project) }
    }

    @Test func arrangesTracks() throws {
        var fixture = TimelineFixture([(0, 0, 6)])
        let added = try run("add_track", ["kind": "audio", "name": "Music"], on: &fixture.project)["track_id"]
        #expect(fixture.project.tracks.last?.name == "Music")
        try run("update_track", ["track_id": added, "muted": true, "name": ""], on: &fixture.project)
        let track = try #require(fixture.project.summary()["tracks"].array?.last)
        #expect(track["muted"] == true)
        #expect(track["name"].isNull)
        try run("delete_track", ["track_id": added], on: &fixture.project)
        #expect(fixture.project.tracks.count == 1)
    }

    @Test func marksAndCaptions() throws {
        var fixture = TimelineFixture([(0, 0, 6)])
        let markers = try run("add_markers", ["markers": [["time": 1, "name": "Beat"], ["time": 2]]], on: &fixture.project)["marker_ids"]
        #expect(fixture.project.markers.map(\.name) == ["Beat", ""])
        try run("delete_markers", ["marker_ids": markers], on: &fixture.project)
        #expect(fixture.project.markers.isEmpty)

        let captions = try run("set_captions", ["captions": [
            ["start": 0, "end": 2, "text": "Hello"], ["start": 2, "end": 4, "text": "there"],
        ]], on: &fixture.project)["captions"]
        #expect(captions.array?.map { $0["text"] } == ["Hello", "there"])
        let first = try #require(captions.array?.first?["id"])
        try run("delete_captions", ["caption_ids": [first]], on: &fixture.project)
        try run("set_captions", ["captions": [["start": 1, "end": 2, "text": "New"]], "replace_all": true], on: &fixture.project)
        #expect(fixture.project.captions.captions.map(\.text) == ["New"])
    }

    @Test func changesProjectSettings() throws {
        var fixture = TimelineFixture([(0, 0, 6)])
        let result = try run("set_project_settings", ["width": 1081, "height": 1920, "frame_rate": 24], on: &fixture.project)
        #expect(result["width"] == 1080)
        #expect(result["height"] == 1920)
        #expect(result["frame_rate"] == 24)
        try run("remove_media", ["media_ids": [JSON(id: fixture.video.id)]], on: &fixture.project)
        #expect(fixture.project.media.map(\.name) == ["image"])
        #expect(fixture.project.tracks.flatMap(\.clips).isEmpty)
    }

    @Test func timesReadBackAsTheSameFrame() {
        var project = Project()
        project.settings.frameDuration = ProjectSettings.frameDuration(nearestRate: 29.97)
        for frame in [1, 7, 1000, 107_892] {
            let time = project.time(Double(frame) * 1001 / 30_000)
            #expect(project.time(JSON(seconds: time.seconds).double ?? 0) == time)
        }
    }
}
