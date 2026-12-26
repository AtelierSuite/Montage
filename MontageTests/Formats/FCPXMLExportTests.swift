import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// A video of 20 seconds with stereo sound, for projects that are exported.
func video(_ name: String) -> MediaItem {
    MediaItem(name: name, kind: .video, location: .package(path: "Media/\(name)"), metadata: MediaMetadata(
        duration: CMTime(value: 20, timescale: 1), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30,
        audioChannelCount: 2, audioSampleRate: 48000
    ))
}

struct FCPXMLExportTests {
    private static let dtd = URL(fileURLWithPath:
        "/Applications/Final Cut Pro Creator Studio.app/Contents/Frameworks/Interchange.framework/Versions/A/Resources/FCPXMLv1_11.dtd")
    private static let alternateDTD = URL(fileURLWithPath:
        "/Applications/Final Cut Pro.app/Contents/Frameworks/Interchange.framework/Versions/A/Resources/FCPXMLv1_11.dtd")
    private static let xmllint = URL(fileURLWithPath: "/usr/bin/xmllint")

    /// Final Cut's DTD, where Final Cut is installed to read it from, or a
    /// copy kept with the interchange corpus.
    private static var installedDTD: URL? {
        [dtd, alternateDTD, Samples.interchange.appending(path: "_dtd/FCPXMLv1_11.dtd")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static var canValidate: Bool {
        installedDTD != nil && FileManager.default.isExecutableFile(atPath: xmllint.path)
    }

    private func seconds(_ value: Int64, _ timescale: Int32 = 1) -> CMTime {
        CMTime(value: value, timescale: timescale)
    }

    /// Something of everything the export writes, on frames of the project.
    private func sampleProject() -> Project {
        let opening = video("IMG_1805.MOV"), second = video("IMG_1813.MOV"), sound = video("IMG_1841.MOV")
        let tree = MediaItem(name: "Tree.png", kind: .image, location: .package(path: "Media/Tree.png"),
                             metadata: MediaMetadata(naturalSize: CGSize(width: 1024, height: 768)))

        var first = Clip(mediaID: opening.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(3)))
        first.volume = Animatable(0.5, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(1), value: 0.5)])
        first.opacity = Animatable(0.9)
        first.transform.position = Animatable(CGPoint(x: 0.75, y: 0.25))
        first.transform.scale = Animatable(0.8, keyframes: [
            Keyframe(time: .zero, value: 0.8, interpolation: .easeInOut), Keyframe(time: seconds(2), value: 1.2),
        ])
        first.transform.rotation = Animatable(10)
        var blur = Mosaic()
        blur.style = .blur
        blur.scale = Animatable(0.01)
        var correction = ColorCorrection()
        correction.exposure = Animatable(0.5, keyframes: [Keyframe(time: seconds(1), value: 0.5), Keyframe(time: seconds(2), value: 1)])
        first.effects = [
            Effect(.mosaic(blur)), Effect(isEnabled: false, .colorCorrection(correction)),
            Effect(isEnabled: false, .unsupported(UnsupportedEffect(
                format: "fcpxml", identifier: "com.example.fxplug.glow", name: "Glow", isVideo: true,
                parameters: [.init(name: "Radius", key: "1", value: "12")],
                original: #"<filter-video ref="e2" name="Glow"><param name="Radius" key="1" value="12"/></filter-video>"#
            ))),
        ]
        var later = Clip(mediaID: second.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)), timelineStart: seconds(5))
        later.isAudioDetached = true

        var still = Clip(mediaID: tree.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)), timelineStart: seconds(1))
        still.opacity = Animatable(1, keyframes: [Keyframe(time: .zero, value: 0), Keyframe(time: seconds(1, 2), value: 1)])

        var music = Clip(mediaID: sound.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)), timelineStart: seconds(1, 2))
        var pan = Pan()
        pan.position = Animatable(-0.25)
        music.effects = [Effect(.pan(pan))]
        let echo = Clip(mediaID: opening.id, sourceRange: CMTimeRange(start: seconds(8), duration: seconds(1)), timelineStart: seconds(6))

        return Project(
            settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: seconds(1, 30)),
            media: [opening, second, sound, tree],
            tracks: [
                Track(kind: .video, clips: [first, later]), Track(kind: .video, clips: [still]),
                Track(kind: .audio, clips: [music]), Track(kind: .audio, clips: [echo]),
            ],
            markers: [Marker(time: seconds(1), name: "Look here"), Marker(time: seconds(4), name: "In the gap")]
        )
    }

    private let resolver = MediaResolver { URL(fileURLWithPath: "/Volumes/Media").appending(path: $0.name) }

    private func export(_ project: Project) -> Data {
        ProjectInterchange.fcpxml(for: project, named: "Round Trip", mediaResolver: resolver)
    }

    @Test func roundTripsThroughFCPXML() throws {
        let project = sampleProject()
        let imported = try ProjectInterchange.read(export(project))
        #expect(imported.name == "Round Trip")
        #expect(imported.project.settings == project.settings)
        #expect(imported.project.tracks.map(\.kind) == project.tracks.map(\.kind))
        let byName = { (media: [MediaItem]) in media.sorted { $0.name < $1.name } }
        #expect(byName(imported.project.media).map(\.name) == byName(project.media).map(\.name))
        for (original, back) in zip(byName(project.media), byName(imported.project.media)) {
            #expect(back.kind == original.kind)
            #expect(back.metadata == original.metadata)
        }

        for (track, back) in zip(project.tracks, imported.project.tracks) {
            #expect(back.clips.count == track.clips.count)
            for (clip, copy) in zip(track.clips, back.clips) {
                let name = project.mediaItem(id: clip.mediaID)?.name
                #expect(imported.project.mediaItem(id: copy.mediaID)?.name == name)
                #expect(copy.sourceRange == clip.sourceRange)
                #expect(copy.timelineStart == clip.timelineStart)
                #expect(copy.isAudioDetached == clip.isAudioDetached)
                expectClose(copy.volume, clip.volume)
                expectClose(copy.opacity, clip.opacity)
                expectClose(copy.transform.scale, clip.transform.scale)
                expectClose(copy.transform.rotation, clip.transform.rotation)
                #expect(abs(copy.transform.position.value.x - clip.transform.position.value.x) < 0.00001)
                #expect(abs(copy.transform.position.value.y - clip.transform.position.value.y) < 0.00001)
                #expect(copy.effects.count == clip.effects.count)
                for (effect, copied) in zip(clip.effects, copy.effects) {
                    #expect(copied.isEnabled == effect.isEnabled)
                    switch (effect.kind, copied.kind) {
                    case (.mosaic(let a), .mosaic(let b)):
                        #expect(a.style == b.style)
                        expectClose(a.scale, b.scale)
                    case (.colorCorrection, .colorCorrection), (.pan, .pan):
                        #expect(copied.kind == effect.kind)
                    case (.unsupported(let a), .unsupported(let b)):
                        #expect(a.identifier == b.identifier && a.name == b.name && a.parameters == b.parameters)
                    default:
                        Issue.record("\(effect.kind) came back as \(copied.kind)")
                    }
                }
            }
        }
        #expect(imported.project.markers.map(\.name) == project.markers.map(\.name))
        #expect(imported.project.markers.map(\.time) == project.markers.map(\.time))
        // Nothing went missing on the way, other than the Glow it never had.
        #expect(imported.report.items.map(\.issue) == [.unsupportedEffect(name: "Glow")])
    }

    @Test func roundTripsEffectMasks() throws {
        var project = sampleProject()
        var pixellate = Mosaic()
        pixellate.style = .pixelate
        var checkerboard = Mosaic()
        checkerboard.style = .checkerboard
        let face = Mask(.ellipse, center: CGPoint(x: 0.3, y: 0.4), size: CGSize(width: 0.2, height: 0.25), feather: 0.02)
        let box = Mask(.rectangle, isInverted: true)
        let clipID = project.tracks[0].clips[0].id
        project.updateClip(clipID) {
            $0.effects = [
                Effect(.mosaic(pixellate), mask: face),
                Effect(.mosaic(checkerboard), mask: box),
                Effect(.colorCorrection(ColorCorrection()), mask: face),
                Effect(.mosaic(pixellate)),
            ]
        }
        let imported = try ProjectInterchange.read(export(project))
        let effects = imported.project.tracks[0].clips[0].effects
        #expect(effects.map(\.mask) == [face, box, face, nil])
        #expect(effects.prefix(3).map(\.kind) == project.tracks[0].clips[0].effects.prefix(3).map(\.kind))
    }

    private func expectClose(_ a: Animatable<Double>, _ b: Animatable<Double>, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(a.value - b.value) < 0.00001, sourceLocation: sourceLocation)
        #expect(a.keyframes.map(\.time) == b.keyframes.map(\.time), sourceLocation: sourceLocation)
        #expect(zip(a.keyframes, b.keyframes).allSatisfy { abs($0.value - $1.value) < 0.00001 && $0.interpolation == $1.interpolation },
                sourceLocation: sourceLocation)
    }

    @Test func roundTripsCropsFadesAndPitch() throws {
        var project = sampleProject()
        let clipID = project.tracks[0].clips[0].id
        project.updateClip(clipID) {
            $0.crop = ClipCrop(left: 0.2, bottom: 0.1)
            $0.crop.right = Animatable(0, keyframes: [Keyframe(time: seconds(0), value: 0), Keyframe(time: seconds(1), value: 0.5)])
            $0.audioFadeIn = seconds(1, 2)
            $0.audioFadeOut = seconds(1, 4)
            $0.preservesPitch = false
            $0.speed = ClipSpeed(media: 2, timeline: 1)!
        }
        let clip = try #require(try ProjectInterchange.read(export(project)).project.tracks[0].clips.first)
        #expect(abs(clip.crop.left.value - 0.2) < 1e-6 && abs(clip.crop.bottom.value - 0.1) < 1e-6 && clip.crop.top.value == 0)
        #expect(clip.crop.right.keyframes.map(\.time) == [.zero, seconds(1)])
        #expect(abs((clip.crop.right.keyframes.last?.value ?? 0) - 0.5) < 1e-6)
        #expect(clip.audioFadeIn == seconds(1, 2) && clip.audioFadeOut == seconds(1, 4))
        #expect(!clip.preservesPitch)
    }

    @Test func roundTripsHDR() throws {
        var hdr = video("IMG_1805.MOV")
        hdr.metadata.isHDR = true
        let clip = Clip(mediaID: hdr.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(3)))
        let project = Project(settings: ProjectSettings(colorSpace: .hlg), media: [hdr], tracks: [Track(kind: .video, clips: [clip])])
        let imported = try ProjectInterchange.read(export(project)).project
        #expect(imported.settings.colorSpace == .hlg)
        #expect(imported.media.first?.metadata.isHDR == true)
    }

    @Test func writesAStorylineWithConnectedClips() throws {
        let root = try MarkupElement.parse(export(sampleProject()))
        #expect(root["version"] == "1.11")
        let spine = try #require(root.allDescendants.first { $0.name == "spine" })
        // The first clip, a gap to the second, the second, and a gap to the end.
        #expect(spine.children.map(\.name) == ["asset-clip", "gap", "asset-clip"])
        #expect(spine.children[1]["duration"] == "2s")
        let connected = spine.children[0].children.filter { $0["lane"] != nil }
        #expect(connected.map { $0["lane"] } == ["1", "-1"])
        #expect(connected.map(\.name) == ["video", "asset-clip"])
        // In the first clip's own time, which starts at 1s.
        #expect(connected.map { $0["offset"] } == ["2s", "3/2s"])
        #expect(connected[1]["srcEnable"] == "audio")
        #expect(spine.children[2]["srcEnable"] == "video")
        let echo = try #require(spine.children[2].children.first { $0["lane"] == "-2" })
        #expect(echo["offset"] == "1s")
        let source = try #require(root.allDescendants.first { $0.name == "media-rep" })
        #expect(source["src"] == "file:///Volumes/Media/IMG_1805.MOV")
    }

    @Test func putsMarkersOnThePrimaryStoryline() throws {
        var project = sampleProject()
        project.markers.append(Marker(time: seconds(7), name: "The end"))
        let spine = try #require(try MarkupElement.parse(export(project)).allDescendants.first { $0.name == "spine" })
        let markers = spine.children.map { $0.children("marker") }
        // In each element's own time: the first clip's starts at 1s, the gap's at 0s.
        #expect(markers[0].map { $0["start"] } == ["2s"])
        #expect(markers[0].first?["value"] == "Look here")
        #expect(markers[0].first?["duration"] == "1/30s")
        #expect(markers[1].map { $0["start"] } == ["1s"])
        // One at the very end goes on the last frame.
        #expect(markers[2].map { $0["start"] } == ["59/30s"])
        // After the connected clips, as Final Cut's DTD has it.
        let first = spine.children[0].children.map(\.name)
        #expect(first.firstIndex(of: "marker")! > first.lastIndex(of: "asset-clip")!)
        #expect(first.firstIndex(of: "marker")! < first.firstIndex(of: "filter-video")!)
    }

    @Test func writesColorCorrectionAsColorAdjustments() throws {
        let root = try MarkupElement.parse(export(sampleProject()))
        let effect = try #require(root.allDescendants.first { $0.name == "effect" && $0["name"] == "Color Adjustments" })
        #expect(effect["uid"] == "FxPlug:7E2022A5-202B-4EEB-A311-AC2B585D01B0")
        let filter = try #require(root.allDescendants.first { $0.name == "filter-video" && $0["ref"] == effect["id"] })
        #expect(filter["enabled"] == "0")
        // Final Cut's own settings, as it writes them: its plug-in's version.
        let config = try #require(filter.children("data").first { $0["key"] == "effectConfig" }?.text)
        let archived = try #require(Data(base64Encoded: config))
        let settings = try NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSDictionary.self, NSNumber.self, NSString.self], from: archived)
        #expect((settings as? NSDictionary)?["pluginVersion"] as? Int == 2)
        #expect(filter.children("data").contains { $0["key"] == "com.tsubuzaki.Montage.effect" })

        let params = filter.children("param")
        #expect(params.map { $0["key"] } == ["3", "17", "16"])
        #expect(params.map { $0["value"] } == ["94.48", "0", "0"])
        // Half a stop to a stop, in the clip's own time, which starts at 1s.
        // A stop is past what Final Cut's Exposure can raise white by.
        let keyframes = params[0].child("keyframeAnimation")?.children("keyframe") ?? []
        #expect(keyframes.map { $0["time"] } == ["2s", "3s"])
        #expect(keyframes.map { $0["value"] } == ["94.48", "100"])
    }

    @Test func readsFinalCutsColorAdjustments() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.11">
            <resources>
                <format id="r1" frameDuration="1/30s" width="1920" height="1080"/>
                <asset id="r2" name="Clip" start="0s" duration="10s" hasVideo="1" format="r1">
                    <media-rep kind="original-media" src="file:///Volumes/Media/Clip.mov"/>
                </asset>
                <effect id="r3" name="Farbanpassungen" uid="FxPlug:7E2022A5-202B-4EEB-A311-AC2B585D01B0"/>
            </resources>
            <library><event name="Event"><project name="Colour">
                <sequence format="r1" duration="2s" tcStart="0s">
                    <spine>
                        <asset-clip ref="r2" offset="0s" name="Clip" duration="2s">
                            <filter-video ref="r3" name="Farbanpassungen">
                                <param name="Control Range" key="19" value="0 (SDR)"/>
                                <param name="Exposure" key="3" value="-19"/>
                                <param name="Contrast" key="17" value="20"/>
                                <param name="Saturation" key="16" value="-50"/>
                            </filter-video>
                        </asset-clip>
                    </spine>
                </sequence>
            </project></event></library>
        </fcpxml>
        """
        let imported = try ProjectInterchange.read(Data(xml.utf8))
        let clip = try #require(imported.project.tracks.first?.clips.first)
        guard case .colorCorrection(let correction) = clip.effects.first?.kind else {
            Issue.record("No colour correction")
            return
        }
        // Exposure lowers white by 0.31 × 0.19, as a gain.
        #expect(correction.exposure.value == 0)
        #expect(abs(correction.gain.value.red - 0.9411) < 0.00001)
        #expect(abs(correction.contrast.value - EffectMapping.FCPColorAdjustments.contrast(20)) < 0.00001)
        #expect(abs(correction.saturation.value - 0.5) < 0.00001)
    }

    /// A project with a clip at half speed, after one at its own speed.
    private func retimedProject() -> Project {
        let media = video("IMG_1805.MOV")
        let first = Clip(mediaID: media.id, sourceRange: CMTimeRange(start: seconds(1), duration: seconds(2)))
        var slow = Clip(mediaID: media.id, sourceRange: CMTimeRange(start: seconds(4), duration: seconds(1)), timelineStart: seconds(2))
        slow.speed = ClipSpeed(media: 1, timeline: 2)!
        return Project(
            settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: seconds(1, 30)),
            media: [media], tracks: [Track(kind: .video, clips: [first, slow])]
        )
    }

    @Test func writesAConstantSpeedAsATimeMap() throws {
        let project = retimedProject()
        let root = try MarkupElement.parse(export(project))
        let clips = root.allDescendants.filter { $0.name == "asset-clip" }
        #expect(clips.first?.child("timeMap") == nil)
        let points = clips.last?.child("timeMap")?.children("timept") ?? []
        #expect(points.map { $0["time"] } == ["4s", "6s"])
        #expect(points.map { $0["value"] } == ["4s", "5s"])
        #expect(clips.last?["duration"] == "2s")

        let back = try ProjectInterchange.read(export(project))
        #expect(!back.report.items.contains { $0.issue == .speedChange })
        let slow = try #require(back.project.tracks.first?.clips.last)
        #expect(slow.speed == ClipSpeed(media: 1, timeline: 2))
        #expect(slow.sourceRange == CMTimeRange(start: seconds(4), duration: seconds(1)))
        #expect(slow.timelineRange == CMTimeRange(start: seconds(2), duration: seconds(2)))
    }

    @Test func laysADissolveOverTheCut() throws {
        var project = retimedProject()
        let clips = try #require(project.tracks.first).clips
        project.transitions = [ClipTransition(from: clips[0].id, to: clips[1].id, beforeCut: seconds(1, 2), afterCut: seconds(1, 2))]
        let root = try MarkupElement.parse(export(project))
        let spine = try #require(root.allDescendants.first { $0.name == "spine" })
        #expect(spine.children.map(\.name) == ["asset-clip", "transition", "asset-clip"])
        let transition = spine.children[1]
        #expect(transition["offset"] == "3/2s" && transition["duration"] == "1s")
        let effect = root.allDescendants.first { $0.name == "effect" && $0["id"] == transition.child("filter-video")?["ref"] }
        #expect(effect?["uid"] == "FxPlug:4731E73A-8DAC-4113-9A30-AE85B1761265")

        let back = try ProjectInterchange.read(export(project))
        #expect(back.report.isEmpty, "\(back.report.items.map(\.issue))")
        let placed = try #require(back.project.placedTransitions().first?.transition)
        #expect(placed.beforeCut == seconds(1, 2) && placed.afterCut == seconds(1, 2))
        #expect(back.project.tracks.first?.clips.map(\.timelineRange) == clips.map(\.timelineRange))
    }

    /// A clip on the primary storyline, and two overlay clips over it
    /// joined by a dissolve.
    private func overlayDissolveProject() -> Project {
        let media = video("IMG_1805.MOV"), overlay = video("IMG_1813.MOV")
        let base = Clip(mediaID: media.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(6)))
        let first = Clip(mediaID: overlay.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)), timelineStart: seconds(1))
        let second = Clip(mediaID: overlay.id, sourceRange: CMTimeRange(start: seconds(5), duration: seconds(2)), timelineStart: seconds(3))
        var project = Project(
            settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: seconds(1, 30)),
            media: [media, overlay], tracks: [Track(kind: .video, clips: [base]), Track(kind: .video, clips: [first, second])]
        )
        project.transitions = [ClipTransition(from: first.id, to: second.id, duration: seconds(1))]
        return project
    }

    @Test func laysADissolveBetweenConnectedClipsInAStorylineOfTheirOwn() throws {
        let project = overlayDissolveProject()
        let root = try MarkupElement.parse(export(project))
        let connected = try #require(root.allDescendants.first { $0.name == "spine" && $0["lane"] == "1" })
        #expect(connected["offset"] == "1s")
        #expect(connected.children.map(\.name) == ["asset-clip", "transition", "asset-clip"])
        #expect(connected.children.map { $0["offset"] } == ["1s", "5/2s", "3s"])
        #expect(connected.children.allSatisfy { $0["lane"] == nil })

        let back = try ProjectInterchange.read(export(project))
        #expect(back.report.isEmpty, "\(back.report.items.map(\.issue))")
        let placed = try #require(back.project.placedTransitions().first)
        #expect(placed.trackIndex == 1)
        #expect(placed.transition.beforeCut == seconds(1, 2) && placed.transition.afterCut == seconds(1, 2))
        #expect(back.project.tracks[1].clips.map(\.timelineRange) == project.tracks[1].clips.map(\.timelineRange))
    }

    @Test func roundTripsBlendModesAndFrameFits() throws {
        var project = overlayDissolveProject()
        project.transitions = []
        let wide = MediaItem(name: "Wide.mov", kind: .video, location: .package(path: "Media/Wide.mov"), metadata: MediaMetadata(
            duration: seconds(20), naturalSize: CGSize(width: 1440, height: 1080), nominalFrameRate: 30
        ))
        project.media.append(wide)
        var stretched = Clip(mediaID: wide.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(1)), timelineStart: seconds(5))
        stretched.fit = .stretch
        stretched.transform.scale = Animatable(0.5)
        project.tracks[1].insert(stretched)
        let ids = project.tracks[1].clips.map(\.id)
        project.tracks[1].update(ids[0]) { $0.blendMode = .multiply }
        project.tracks[1].update(ids[1]) {
            $0.blendMode = .colorDodge
            $0.opacity = Animatable(0.5)
            $0.fit = .fill
        }

        let root = try MarkupElement.parse(export(project))
        let blends = root.allDescendants.filter { $0.name == "adjust-blend" }
        #expect(blends.map { $0["mode"] } == ["multiply", "colorDodge"])
        #expect(root.allDescendants.filter { $0.name == "adjust-conform" }.map { $0["type"] } == ["fill"])
        #expect(root.allDescendants.compactMap { $0.name == "adjust-transform" ? $0["scale"] : nil } == ["0.666667 0.5"])

        let back = try ProjectInterchange.read(export(project))
        #expect(back.report.isEmpty, "\(back.report.items.map(\.issue))")
        let clips = back.project.tracks[1].clips
        #expect(clips.map(\.blendMode) == [.multiply, .colorDodge, .normal])
        #expect(clips.map(\.fit) == [.fit, .fill, .stretch])
        #expect(abs(clips[2].transform.scale.value - 0.5) < 0.0001)
        #expect(clips[1].opacity.value == 0.5)
        #expect(clips[1].transform.scale.value == 1)
    }

    @Test func readsFinalCutsOtherNamesForBlendModes() {
        #expect(FCPXMLImporter.blendMode("Color Dodge") == .colorDodge)
        #expect(FCPXMLImporter.blendMode("12 (Multiply)") == .multiply)
        #expect(FCPXMLImporter.blendMode("Linear Dodge") == .add)
        #expect(FCPXMLImporter.blendMode("stencilAlpha") == nil)
    }

    @Test func turnsOffHiddenTracksAndSilencesMutedOnes() throws {
        var project = overlayDissolveProject()
        project.transitions = []
        project.tracks[1].isHidden = true
        let sound = video("IMG_1841.MOV")
        project.media.append(sound)
        project.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: sound.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(2)))], isMuted: true))
        var detached = project.tracks[1].clips[1]
        detached.isAudioDetached = true
        project.tracks[1].update(detached.id) { $0 = detached }

        let root = try MarkupElement.parse(export(project))
        let clips = root.allDescendants.filter { $0.name == "asset-clip" }
        let hidden = clips.filter { $0["lane"] == "1" }
        // Its sound still plays; with its sound detached, nothing of it does.
        #expect(hidden.map { $0["srcEnable"] } == ["audio", nil])
        #expect(hidden.map { $0["enabled"] } == [nil, "0"])
        #expect(hidden[0].child("adjust-transform") == nil)
        let muted = try #require(clips.first { $0["lane"] == "-1" })
        #expect(muted.child("adjust-volume")?["amount"] == "-96dB")
    }

    @Test func foldsGainIntoTheVolume() throws {
        var project = sampleProject()
        project.tracks[3].update(project.tracks[3].clips[0].id) { clip in
            var gain = Gain()
            gain.decibels = Animatable(6)
            clip.effects = [Effect(.gain(gain))]
        }
        let root = try MarkupElement.parse(export(project))
        let volumes = root.allDescendants.filter { $0.name == "adjust-volume" }.compactMap { $0["amount"] }
        #expect(volumes.contains("6dB"))
    }

    @Test func connectsClipsToAStillInItsOwnTime() throws {
        var project = sampleProject()
        let tree = project.media[3], opening = project.media[0]
        // A still trimmed from its start, as an import's cut at a transition leaves it.
        project.tracks = [
            Track(kind: .video, clips: [Clip(mediaID: tree.id, sourceRange: CMTimeRange(start: seconds(2), duration: seconds(4)))]),
            Track(kind: .video, clips: [Clip(mediaID: opening.id, sourceRange: CMTimeRange(start: .zero, duration: seconds(1)),
                                             timelineStart: seconds(1))]),
        ]
        let spine = try #require(try MarkupElement.parse(export(project)).allDescendants.first { $0.name == "spine" })
        #expect(spine.children[0].name == "video")
        #expect(spine.children[0]["start"] == "0s")
        #expect(spine.children[0].children.first { $0["lane"] == "1" }?["offset"] == "1s")
    }

    @Test func putsCutsOnTheProjectsFrames() throws {
        var project = sampleProject()
        project.tracks = [Track(kind: .video, clips: [
            Clip(mediaID: project.media[0].id, sourceRange: CMTimeRange(start: seconds(1, 100), duration: seconds(99, 100))),
        ])]
        let clip = try #require(try MarkupElement.parse(export(project)).allDescendants.first { $0.name == "asset-clip" })
        #expect(clip["start"] == "0s")
        #expect(clip["duration"] == "1s")
    }

    @Test func coversClipsOfMediaThatWasntProbed() throws {
        let missing = MediaItem(name: "A001.mov", kind: .video, location: .package(path: "Media/A001.mov"), metadata: MediaMetadata())
        let clip = Clip(mediaID: missing.id, sourceRange: CMTimeRange(start: seconds(3600), duration: seconds(5)))
        let project = Project(
            settings: ProjectSettings(renderSize: CGSize(width: 1920, height: 1080), frameDuration: seconds(1, 25)),
            media: [missing], tracks: [Track(kind: .video, clips: [clip])]
        )
        let root = try MarkupElement.parse(export(project))
        let asset = try #require(root.allDescendants.first { $0.name == "asset" })
        #expect(asset["start"] == "0s")
        #expect(asset["duration"] == "3605s")
        #expect(asset["hasVideo"] == "1")
        let format = try #require(root.allDescendants.first { $0.name == "format" && $0["id"] == asset["format"] })
        #expect(format["frameDuration"] == "1/25s")
        #expect(format["width"] == "1920")
    }

    @Test(.enabled(if: canValidate))
    func validatesAgainstFinalCutsDTD() throws {
        let folder = URL.temporaryDirectory.appending(path: "FCPXML-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Copied out of the app: xmllint takes no spaces in the path.
        let dtd = folder.appending(path: "FCPXMLv1_11.dtd")
        try FileManager.default.copyItem(at: try #require(Self.installedDTD), to: dtd)
        let file = folder.appending(path: "Export.fcpxml")
        try export(sampleProject()).write(to: file)
        let titles = folder.appending(path: "Titles.fcpxml")
        try export(FCPXMLTitleTests.project()).write(to: titles)
        let retimed = folder.appending(path: "Retimed.fcpxml")
        var dissolving = retimedProject()
        let clips = dissolving.tracks[0].clips
        dissolving.transitions = [ClipTransition(from: clips[0].id, to: clips[1].id, duration: seconds(1))]
        try export(dissolving).write(to: retimed)
        let overlays = folder.appending(path: "Overlays.fcpxml")
        var overlaid = overlayDissolveProject()
        overlaid.tracks[1].update(overlaid.tracks[1].clips[0].id) {
            $0.blendMode = .screen
            $0.fit = .fill
        }
        overlaid.tracks[0].isMuted = true
        try export(overlaid).write(to: overlays)
        let fixture = InterchangeFixtures.directory.appending(path: "Storylines.fcpxml")

        for document in [file, titles, retimed, overlays, fixture] {
            let process = Process()
            process.executableURL = Self.xmllint
            process.arguments = ["--noout", "--dtdvalid", dtd.path, document.path]
            let errors = Pipe()
            process.standardError = errors
            try process.run()
            process.waitUntilExit()
            let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(process.terminationStatus == 0, "\(document.lastPathComponent): \(output)")
        }
    }
}

struct InterchangeMediaTests {
    @Test(.enabled(if: Samples.isAvailable))
    func copiesInTheMediaItFinds() async throws {
        let imported = try InterchangeFixtures.read("Storylines.fcpxml", baseURL: Samples.directory)
        let store = PackageMediaStore()
        let gathered = await ProjectInterchange.gatherMedia(for: imported, into: store)
        #expect(gathered.issues(.missingMedia).isEmpty)
        for item in gathered.project.media {
            #expect(store.resolver.url(for: item) != nil, "\(item.name)")
        }
        // Read again from the file itself, rather than taken from the project.
        let opening = try #require(gathered.project.media.first { $0.name == "IMG_1805.MOV" })
        #expect(abs(opening.metadata.nominalFrameRate - 30000.0 / 1001) < 0.0001)
        #expect(opening.id == imported.project.media.first { $0.name == "IMG_1805.MOV" }?.id)
    }

    @Test func leavesMediaItCantFindReadyToRelink() async throws {
        let empty = URL.temporaryDirectory.appending(path: "Nothing \(UUID().uuidString)", directoryHint: .isDirectory)
        let imported = try InterchangeFixtures.read("Premiere.xml", baseURL: empty)
        let store = PackageMediaStore()
        let gathered = await ProjectInterchange.gatherMedia(
            for: imported, into: store, takenPaths: ["Media/IMG_1805.MOV"], searchFolders: [empty]
        )
        let missing = gathered.issues(.missingMedia)
        #expect(missing.count == gathered.project.media.count)
        #expect(missing.contains(.missingMedia(file: "/Volumes/Footage/IMG_1805.MOV")))
        for item in gathered.project.media {
            #expect(store.resolver.url(for: item) == nil)
        }
        // Each keeps a place of its own in the package, clear of the project's.
        let paths = gathered.project.packageMediaPaths
        #expect(paths.count == gathered.project.media.count)
        #expect(!paths.contains("Media/IMG_1805.MOV"))
    }
}
