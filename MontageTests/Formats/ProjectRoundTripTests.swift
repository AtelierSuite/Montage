import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// A project with something in every part of the model, saved into a
/// package and read back, and read again as earlier and later builds would
/// have written it.
struct ProjectRoundTripTests {
    private func seconds(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 600)
    }

    private func populatedProject() -> Project {
        let bin = MediaBin(name: "Interviews")
        let video = MediaItem(
            name: "Interview.mov", kind: .video, location: .package(path: "Media/Interview.mov"),
            metadata: MediaMetadata(duration: seconds(20), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 29.97),
            binID: bin.id, sourceTimecode: MediaItem.SourceTimecode(frameDuration: CMTime(value: 1001, timescale: 30000), isDropFrame: true)
        )
        let photo = MediaItem(
            name: "Photo.jpg", kind: .image, location: .bookmark(Data([1, 2, 3])),
            metadata: MediaMetadata(naturalSize: CGSize(width: 4000, height: 3000))
        )

        var correction = ColorCorrection()
        correction.exposure = Animatable(0, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(2), value: 1)])
        correction.lut = ColorLUT.identity(dimension: 2, name: "Warm") { $0 * SIMD3(1, 0.9, 0.8) }
        correction.lutIntensity = Animatable(0.5)
        var mosaic = Mosaic()
        mosaic.style = .checkerboard
        let face = Mask(.ellipse, center: CGPoint(x: 0.3, y: 0.4), size: CGSize(width: 0.2, height: 0.25), feather: 0.02)
        let path = Mask(.path, path: MaskPath([
            .init(CGPoint(x: 0, y: 0)), .init(CGPoint(x: 1, y: 0), inHandle: CGPoint(x: -0.1, y: 0)), .init(CGPoint(x: 0.5, y: 1)),
        ]), isInverted: true)

        var interview = Clip(mediaID: video.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(4)))
        interview.effects = [Effect(.colorCorrection(correction), mask: face), Effect(isEnabled: false, .mosaic(mosaic), mask: path)]
        interview.blendMode = .screen
        interview.fit = .fill
        interview.crop = ClipCrop(left: 0.1, softness: 0.02)
        interview.opacity = Animatable(1, keyframes: [Keyframe(time: .zero, value: 0, interpolation: .bezier(TimingCurve(x1: 0.2, y1: 0, x2: 0.4, y2: 1))), Keyframe(time: seconds(1), value: 1)])
        interview.speed = ClipSpeed(media: 2, timeline: 1)!
        var second = Clip(mediaID: video.id, sourceRange: CMTimeRange(start: seconds(10), duration: seconds(4)), timelineStart: seconds(2))
        second.isAudioDetached = true

        var still = Clip(content: .image(photo.id), sourceRange: CMTimeRange(start: .zero, duration: seconds(5)))
        still.applyKenBurns()

        var text = TextContent("Chapter One")
        text.style.background = TextBackground(isEnabled: true)
        let title = Clip(content: .text(text), sourceRange: CMTimeRange(start: .zero, duration: seconds(3)), timelineStart: seconds(1))
        let star = Clip(content: .shape(ShapeContent(.star, sides: 6)), sourceRange: CMTimeRange(start: .zero, duration: seconds(2)))

        var gain = Gain()
        gain.decibels = Animatable(-6)
        let audio = Clip(mediaID: video.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(4)), effects: [Effect(.gain(gain))])

        let transition = ClipTransition(from: interview.id, to: second.id, duration: seconds(1))
        return Project(
            settings: ProjectSettings(renderSize: CGSize(width: 3840, height: 2160), frameDuration: CMTime(value: 1001, timescale: 30000)),
            media: [video, photo],
            bins: [bin],
            tracks: [
                Track(kind: .video, clips: [interview, second]),
                Track(kind: .video, clips: [still], isHidden: true),
                Track(kind: .video, clips: [title, star].sorted { $0.timelineStart < $1.timelineStart }),
                Track(kind: .audio, clips: [audio], isMuted: true),
            ],
            markers: [Marker(time: seconds(3), name: "Cut here")],
            transitions: [transition]
        )
    }

    private func savedJSON(_ project: Project) throws -> ProjectMigration.JSONObject {
        let package = try ProjectPackage.fileWrapper(for: project, existing: nil)
        let data = try #require(package.fileWrappers?["project.json"]?.regularFileContents)
        return try #require(try JSONSerialization.jsonObject(with: data) as? ProjectMigration.JSONObject)
    }

    private func read(_ object: Any) throws -> Project {
        try ProjectPackage.decodeProject(from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func aFullyPopulatedProjectComesBackFromItsPackage() throws {
        let project = populatedProject()
        let directory = URL.temporaryDirectory.appending(path: "MontageTests \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Populated.montage")
        try ProjectPackage.fileWrapper(for: project, existing: nil).write(to: url, options: .atomic, originalContentsURL: nil)

        let reopened = try ProjectPackage.read(FileWrapper(url: url))
        #expect(reopened == project)
        // Saved again unchanged, it writes the same bytes, so a save is a clean diff.
        let first = try Data(contentsOf: url.appending(path: "project.json"))
        let again = try ProjectPackage.fileWrapper(for: reopened, existing: nil).fileWrappers?["project.json"]?.regularFileContents
        #expect(again == first)
    }

    @Test func aProjectWithoutNewerOptionalFieldsStillOpens() throws {
        var object = try savedJSON(populatedProject())
        let optional: Set<String> = [
            "bins", "markers", "transitions", "binID", "sourceTimecode", "timecode", "effects", "fit", "blendMode",
            "isAudioDetached", "kenBurns", "speed", "crop", "opacity", "volume", "transform", "lut", "lutIntensity",
            "mask", "isMuted", "isHidden", "name", "settings",
        ]
        // A media item's name and a track's are only optional on a track.
        func strip(_ value: Any, keepingName: Bool) -> Any {
            if var object = value as? [String: Any] {
                let isMedia = object["location"] != nil
                for key in object.keys where optional.contains(key) && !(key == "name" && (keepingName || isMedia)) {
                    object[key] = nil
                }
                for (key, child) in object { object[key] = strip(child, keepingName: key == "content") }
                return object
            }
            if let array = value as? [Any] { return array.map { strip($0, keepingName: keepingName) } }
            return value
        }
        object = strip(object, keepingName: false) as! ProjectMigration.JSONObject
        let project = try read(object)
        let clips = project.tracks.flatMap(\.clips)
        #expect(project.tracks.count == 4)
        #expect(project.bins.isEmpty && project.markers.isEmpty && project.transitions.isEmpty)
        #expect(clips.allSatisfy { $0.effects.isEmpty && $0.crop.isEmpty && $0.speed.isNormal && $0.blendMode == .normal })
        #expect(clips.allSatisfy { $0.opacity == Animatable(1) && $0.transform == ClipTransform() && $0.fit == .fit })
        #expect(project.settings == ProjectSettings())
    }

    @Test func unknownValuesFromALaterBuildStillOpen() throws {
        var object = try savedJSON(populatedProject())
        var tracks = try #require(object["tracks"] as? [[String: Any]])
        var clips = try #require(tracks[0]["clips"] as? [[String: Any]])
        clips[0]["blendMode"] = "pinLight"
        clips[0]["fit"] = "smart"
        var effects = try #require(clips[0]["effects"] as? [[String: Any]])
        var mask = try #require(effects[0]["mask"] as? [String: Any])
        mask["shape"] = "star"
        effects[0]["mask"] = mask
        effects.append(["id": UUID().uuidString, "isEnabled": true, "kind": ["type": "glow", "parameters": ["radius": 4]]])
        clips[0]["effects"] = effects
        tracks[0]["clips"] = clips
        var shapeClips = try #require(tracks[2]["clips"] as? [[String: Any]])
        let index = try #require(shapeClips.firstIndex { ($0["content"] as? [String: Any])?["shape"] != nil })
        var content = try #require(shapeClips[index]["content"] as? [String: Any])
        var shape = try #require(content["shape"] as? [String: Any])
        shape["kind"] = "heart"
        content["shape"] = shape
        shapeClips[index]["content"] = content
        tracks[2]["clips"] = shapeClips
        object["tracks"] = tracks
        var transitions = try #require(object["transitions"] as? [[String: Any]])
        transitions[0]["kind"] = "starburst"
        object["transitions"] = transitions

        let project = try read(object)
        let clip = project.tracks[0].clips[0]
        #expect(clip.blendMode == .normal)
        #expect(clip.fit == .fit)
        #expect(clip.effects.count == 3)
        if case .unsupported(let effect) = clip.effects.last?.kind {
            #expect(effect.identifier == "glow")
        } else {
            Issue.record("A later build's effect didn't come back as one kept but doing nothing")
        }
        #expect(clip.effects[0].mask?.shape == .rectangle)
        #expect(project.transitions[0].kind == .crossDissolve)
        #expect(project.tracks[2].clips.contains { if case .shape(let shape) = $0.content { shape.kind == .rectangle } else { false } })
    }
}
