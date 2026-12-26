import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing
import UniformTypeIdentifiers

/// DaVinci Resolve projects built at test time in the layout open-source
/// readers have measured on real exports. No real export is read here.
struct DRPImportTests {
    private let imported: ImportedProject

    init() throws {
        imported = try DRPImporter.read(DRPTestBuilder().archive(), baseURL: nil)
    }

    private func frames(_ count: Int64) -> CMTime {
        CMTime(value: count, timescale: 24)
    }

    private func clipOn(_ kind: Track.Kind, at time: CMTime) -> Clip? {
        imported.project.tracks.filter { $0.kind == kind }.flatMap(\.clips).first { $0.timelineStart == time }
    }

    @Test func readsTheOpenTimelinesSettings() {
        #expect(imported.name == "Edit")
        #expect(imported.report.format == .drp)
        #expect(imported.project.settings.frameDuration == frames(1))
        #expect(imported.project.settings.renderSize == CGSize(width: 1920, height: 1080))
        #expect(imported.report.items.map(\.issue).contains(.otherTimelines(count: 1)))
    }

    @Test func readsTheMediaPool() throws {
        #expect(Set(imported.project.media.map(\.name)) == ["A001.mov", "Logo.png", "Music.wav"])
        let camera = try #require(imported.project.media.first { $0.name == "A001.mov" })
        // The media pool's path, not the timeline's older one.
        #expect(imported.mediaSources[camera.id] == URL(fileURLWithPath: "/Volumes/Media/A001.mov"))
        #expect(camera.kind == .video)
        #expect(camera.metadata.duration == CMTime(value: 20, timescale: 1))
        #expect(camera.metadata.naturalSize == CGSize(width: 3840, height: 2160))
        #expect(camera.metadata.hasAudio)
        let music = try #require(imported.project.media.first { $0.name == "Music.wav" })
        #expect(music.kind == .audio)
        #expect(imported.mediaSources[music.id] == URL(fileURLWithPath: "/Volumes/Media/Audio/Music.wav"))
        // A clip with no path in the media pool takes the timeline's.
        let logo = try #require(imported.project.media.first { $0.name == "Logo.png" })
        #expect(logo.kind == .image)
        #expect(imported.mediaSources[logo.id] == URL(fileURLWithPath: "/Users/editor/Logo.png"))
    }

    @Test func placesClipsFromTheTimelinesStart() throws {
        let opening = try #require(clipOn(.video, at: .zero))
        #expect(opening.sourceRange == CMTimeRange(start: frames(24), duration: frames(48)))
        // Its sound, linked in step on an audio track, plays with it.
        #expect(!opening.isAudioDetached)
        let logo = try #require(clipOn(.video, at: frames(12)))
        #expect(logo.sourceRange.start == .zero)
        #expect(imported.project.tracks.firstIndex { $0.clips.contains(logo) } == 1)
    }

    @Test func flattensACompoundClip() throws {
        let inner = try #require(clipOn(.video, at: frames(48)))
        #expect(inner.sourceRange == CMTimeRange(start: frames(10), duration: frames(24)))
    }

    @Test func takesWholeFramesOfAnInPointAndReportsARetime() throws {
        let retimed = try #require(clipOn(.video, at: frames(72)))
        #expect(retimed.sourceRange == CMTimeRange(start: frames(100), duration: frames(24)))
        #expect(retimed.isAudioDetached)
        #expect(imported.report.items.contains { $0.issue == .speedChange && $0.time == frames(72) })
        #expect(imported.report.items.filter { $0.issue == .speedChange }.count == 1)
    }

    @Test func putsSoundOfItsOwnOnAnAudioTrack() throws {
        let music = try #require(clipOn(.audio, at: .zero))
        #expect(music.duration == frames(96))
        #expect(imported.project.tracks.filter { $0.kind == .audio }.count == 1)
        // Its empty in point is the start of its media, and nothing to report.
        #expect(music.sourceRange.start == .zero)
        #expect(!imported.report.items.contains { $0.clipName == "Music.wav" && $0.issue != .unsupportedEffect(name: "Resolve effects") })
    }

    @Test func importsTimelineMarkers() {
        #expect(imported.project.markers.map(\.time) == [frames(24), frames(60)])
        #expect(imported.project.markers.map(\.name) == ["Cue", "Note only"])
    }

    @Test func keepsEffectsAndGradesTurnedOff() throws {
        let opening = try #require(clipOn(.video, at: .zero))
        guard case .unsupported(let grade) = opening.effects.first?.kind else {
            Issue.record("No grade")
            return
        }
        #expect(grade.name == "Color grade")
        #expect(grade.format == "drp")
        #expect(opening.effects.first?.isEnabled == false)
        let music = try #require(clipOn(.audio, at: .zero))
        #expect(music.effects.count == 1)
    }

    @Test func reportsWhatDidntComeAcross() {
        let issues = imported.report.items.map(\.issue)
        #expect(!issues.contains { if case .transition = $0 { true } else { false } })
        #expect(issues.contains(.generator(name: "Solid Color")))
        #expect(issues.contains(.title))
        #expect(issues.contains(.caption))
        #expect(issues.contains(.unsupportedEffect(name: "Color grade")))
        #expect(issues.contains(.unsupportedEffect(name: "Resolve effects")))
        #expect(imported.report.items.contains { $0.issue == .marker(name: "Focus") && $0.clipName == "A001.mov" })
        #expect(!issues.contains { if case .setting = $0 { true } else { false } })
        #expect(!issues.contains(.movedToNewTrack))
    }

    @Test func bringsInTheCrossDissolve() throws {
        let transition = try #require(imported.project.transitions.first)
        #expect(imported.project.transitions.count == 1)
        #expect(transition.kind == .crossDissolve)
        let placed = try #require(imported.project.placedTransitions().first)
        #expect(placed.transition.timelineRange.start == frames(36))
        let opening = try #require(clipOn(.video, at: .zero))
        #expect(transition.outgoingClipID == opening.id)
    }

    @Test func playsATwoPointRetimeAtItsSpeed() throws {
        func point(_ x: Double, _ y: Double) -> Data {
            ResolveBlobWriter.keyedDictionary([("X", .double(x)), ("Y", .double(y))])
        }
        let keyframes = ResolveBlobWriter.keyedDictionary([("0", .bytes(point(0, 0))), ("1", .bytes(point(1, 2)))])
        let map = ResolveBlobWriter.keyedDictionary([("DbType", .string("Sm2TimeMap")), ("XMax", .double(1)),
                                                     ("YMax", .double(2)), ("KeyframesBA", .bytes(keyframes))])
        let hex = map.map { String(format: "%02x", $0) }.joined()
        var builder = DRPTestBuilder()
        builder.overrides["SeqContainer/0b6f0e2c-edit.xml"] = DRPTestBuilder.container(id: "c", video: [
            DRPTestBuilder.track(0, sequence: "seq-edit", items: [
                DRPTestBuilder.item("Sm2TiVideoClip", id: "i", start: 86400, duration: 24, inPoint: "10",
                                    media: "media-a001", name: "A001.mov", extra: "<MediaTimemapBA>\(hex)</MediaTimemapBA>"),
            ]),
        ])
        let project = try DRPImporter.read(builder.archive(), baseURL: nil)
        let clip = try #require(project.project.tracks.first?.clips.first)
        #expect(clip.speed == ClipSpeed(media: 2, timeline: 1))
        #expect(clip.sourceRange == CMTimeRange(start: frames(20), duration: frames(48)))
        #expect(!project.report.items.contains { $0.issue == .speedChange })
    }

    @Test func readsTheTimelineThatWasOpen() throws {
        var builder = DRPTestBuilder()
        builder.overrides["project.xml"] = builder.entries["project.xml"]!
            .replacingOccurrences(of: "<CurrentTimelineIndex>0<", with: "<CurrentTimelineIndex>1<")
        let alternate = try DRPImporter.read(builder.archive(), baseURL: nil)
        #expect(alternate.name == "Alternate")
        #expect(alternate.project.tracks.flatMap(\.clips).count == 1)
        #expect(alternate.project.markers.isEmpty)
        // Its empty marker blob, and a media pool clip's blob, have no markers to report.
        #expect(!alternate.report.items.contains { if case .marker = $0.issue { true } else { false } })
    }

    @Test func readsAWindowsPathsFileName() throws {
        var builder = DRPTestBuilder()
        builder.overrides["SeqContainer/0b6f0e2c-edit.xml"] = DRPTestBuilder.container(id: "c", video: [
            DRPTestBuilder.track(0, sequence: "seq-edit", items: [
                DRPTestBuilder.item("Sm2TiVideoClip", id: "i", start: 86400, duration: 24, inPoint: "0",
                                    extra: #"<MediaFilePath>D:\Footage\Day 2\B004.mov</MediaFilePath>"#),
            ]),
        ])
        let project = try DRPImporter.read(builder.archive(), baseURL: nil)
        #expect(project.project.media.map(\.name) == ["B004.mov"])
    }
    /// A compound clip shows its first 24 frames: a transition and a
    /// subtitle past them, inside it, aren't brought onto the timeline.
    @Test func leavesOutWhatsInsideACompoundClipPastThePartShown() throws {
        var builder = DRPTestBuilder()
        builder.overrides["SeqContainer/5d1c2a90-compound.xml"] = DRPTestBuilder.container(id: "container-compound", video: [
            DRPTestBuilder.track(0, sequence: "seq-compound", items: [
                DRPTestBuilder.item("Sm2TiVideoClip", id: "item-inner", start: 0, duration: 48, inPoint: "10",
                                    media: "media-a001", name: "A001.mov"),
                DRPTestBuilder.item("Sm2TiTransition", id: "item-inner-dissolve", start: 30, duration: 10,
                                    extra: "<PrettyType>Dip To Color Dissolve</PrettyType>"),
            ]),
        ], subtitle: [
            DRPTestBuilder.track(2, sequence: "seq-compound", items: [
                DRPTestBuilder.item("Sm2TiSubtitle", id: "item-inner-sub", start: 36, duration: 8),
            ]),
        ])
        let project = try DRPImporter.read(builder.archive(), baseURL: nil)
        let issues = project.report.items.map(\.issue)
        #expect(project.project.transitions.count == 1)
        #expect(!issues.contains(.transition(name: "Dip To Color Dissolve")))
        #expect(project.report.items.filter { $0.issue == .caption }.map(\.time) == [.zero])
    }

    /// A compound clip's pictures come with its video item and its other
    /// sound with its audio item, once each time it's used.
    @Test func bringsInACompoundClipWithLinkedSoundOnceEachTimeItsUsed() throws {
        typealias Builder = DRPTestBuilder
        var builder = Builder()
        let starts = [86400, 86448]
        func items(_ tag: String) -> [String] {
            starts.map { Builder.item(tag, id: "\(tag)-\($0)", start: $0, duration: 24, inPoint: "0", media: "media-compound", name: "Compound Clip 1") }
        }
        builder.overrides["SeqContainer/0b6f0e2c-edit.xml"] = Builder.container(
            id: "container-edit", video: [Builder.track(0, sequence: "seq-edit", items: items("Sm2TiVideoClip"))],
            audio: [Builder.track(1, sequence: "seq-edit", items: items("Sm2TiAudioClip"))]
        )
        builder.overrides["SeqContainer/5d1c2a90-compound.xml"] = Builder.container(
            id: "container-compound",
            video: [Builder.track(0, sequence: "seq-compound", items: [
                Builder.item("Sm2TiVideoClip", id: "inner", start: 0, duration: 48, inPoint: "10", media: "media-a001", name: "A001.mov"),
            ])],
            audio: [Builder.track(1, sequence: "seq-compound", items: [
                Builder.item("Sm2TiAudioClip", id: "inner-sound", start: 0, duration: 48, inPoint: "10", media: "media-a001", name: "A001.mov"),
            ]), Builder.track(1, sequence: "seq-compound", items: [
                Builder.item("Sm2TiAudioClip", id: "inner-music", start: 0, duration: 48, inPoint: "", media: "media-music", name: "Music.wav"),
            ])]
        )
        let tracks = try DRPImporter.read(builder.archive(), baseURL: nil).project.tracks
        let pictures = tracks.filter { $0.kind == .video }.flatMap(\.clips)
        #expect(pictures.map(\.timelineStart) == [.zero, frames(48)])
        #expect(pictures.allSatisfy { !$0.isAudioDetached })
        #expect(tracks.filter { $0.kind == .audio }.flatMap(\.clips).map(\.timelineStart) == [.zero, frames(48)])
    }

    /// Picture and sound linked in step are one clip, whichever kind of
    /// track the container lists first.
    @Test func mergesLinkedSoundListedBeforeItsPicture() throws {
        var builder = DRPTestBuilder()
        let video = DRPTestBuilder.track(0, sequence: "seq-edit", items: [
            DRPTestBuilder.item("Sm2TiVideoClip", id: "item-a001", start: 86400, duration: 48, inPoint: "24",
                                media: "media-a001", name: "A001.mov"),
        ])
        let audio = DRPTestBuilder.track(1, sequence: "seq-edit", items: [
            DRPTestBuilder.item("Sm2TiAudioClip", id: "item-a001-sound", start: 86400, duration: 48, inPoint: "24",
                                media: "media-a001", name: "A001.mov"),
        ])
        builder.overrides["SeqContainer/0b6f0e2c-edit.xml"] = #"<?xml version="1.0" encoding="UTF-8"?>"# + """
            <Sm2SequenceContainer DbId="container-edit"><FieldsBlob/><AudioTrackVec>\(audio)</AudioTrackVec>\
            <VideoTrackVec>\(video)</VideoTrackVec><SubtitleTrackVec></SubtitleTrackVec></Sm2SequenceContainer>
            """
        let project = try DRPImporter.read(builder.archive(), baseURL: nil)
        let picture = try #require(project.project.tracks.first { $0.kind == .video }?.clips.first)
        #expect(!picture.isAudioDetached)
        #expect(project.project.tracks.filter { $0.kind == .audio }.flatMap(\.clips).isEmpty)
    }
}

/// Projects that can't be read, and are refused with a reason.
struct DRPRefusalTests {
    private func read(_ builder: DRPTestBuilder) throws -> ImportedProject {
        try DRPImporter.read(builder.archive(), baseURL: nil)
    }

    @Test func refusesVersionsThatHaventBeenTried() {
        var builder = DRPTestBuilder()
        builder.appVersion = "17.1.1.0009"
        builder.projectVersion = "10"
        #expect(throws: ResolveProjectError.unsupportedVersion("17.1.1.0009")) { try read(builder) }
        builder.appVersion = "18.1.0.0005"
        builder.projectVersion = "12"
        #expect(throws: ResolveProjectError.unsupportedVersion("18.1.0.0005")) { try read(builder) }
        builder.appVersion = "22.0.0.0001"
        builder.projectVersion = "18"
        #expect(throws: ResolveProjectError.unsupportedVersion("22.0.0.0001")) { try read(builder) }
    }

    @Test func acceptsTheVersionsCheckedAgainstRealExports() throws {
        for (app, schema) in [
            ("18.1.0.0016", "11"), ("18.5.1.0006", "13"), ("19.1.4.0011", "14"), ("20.3.1.0006", "15"), ("21.1.1.0010", "17"),
        ] {
            var builder = DRPTestBuilder()
            builder.appVersion = app
            builder.projectVersion = schema
            #expect(try read(builder).name == "Edit")
        }
    }

    /// An older version is refused for its version even when its XML
    /// doesn't parse, as some Resolve 17 projects' doesn't.
    @Test func checksTheVersionBeforeParsing() {
        var builder = DRPTestBuilder()
        builder.overrides["project.xml"] = #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n"
            + #"<!--DbAppVer="17.2.2.0004" DbPrjVer="10"-->"# + "\n" + "<SM_Project DbId=\"p\"><Gallery::GyGallery <<</SM_Project>"
        #expect(throws: ResolveProjectError.unsupportedVersion("17.2.2.0004")) { try read(builder) }
        // A version that's read, with the same damage, is damaged.
        builder.overrides["project.xml"] = #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n"
            + #"<!--DbAppVer="19.1.4.0011" DbPrjVer="14"-->"# + "\n" + "<SM_Project DbId=\"p\"><Gallery::GyGallery <<</SM_Project>"
        #expect(throws: ResolveProjectError.damaged) { try read(builder) }
    }

    @Test func refusesAProjectWithNoVersion() {
        var builder = DRPTestBuilder()
        builder.projectVersion = nil
        #expect(throws: ResolveProjectError.unsupportedVersion("")) { try read(builder) }
        // Resolve 8 wrote it on the root element.
        builder.overrides["project.xml"] = #"<?xml version="1.0"?><SM_Project DbId="p" DbAppVer="8.2 (#153)"/>"#
        #expect(throws: ResolveProjectError.unsupportedVersion("8.2 (#153)")) { try read(builder) }
    }

    @Test func explainsTheRefusalAndPointsToFCPXML() {
        let error = ResolveProjectError.unsupportedVersion("17.1.1.0009")
        #expect(error.errorDescription?.contains("17.1.1.0009") == true)
        #expect(error.recoverySuggestion?.contains("FCPXML") == true)
        #expect(ResolveProjectError.unsupportedVersion("").errorDescription?.isEmpty == false)
        #expect(ResolveProjectError.damaged.errorDescription != ResolveProjectError.notAProject.errorDescription)
    }

    @Test func refusesArchivesThatArentProjects() throws {
        let other = try TestZip.archive([TestZip.File("readme.txt", "hello")])
        #expect(throws: ResolveProjectError.notAProject) { try DRPImporter.read(other, baseURL: nil) }
        var builder = DRPTestBuilder()
        builder.overrides["project.xml"] = #"<?xml version="1.0"?><!--DbAppVer="19.1.4.0011" DbPrjVer="14"--><Something/>"#
        #expect(throws: ResolveProjectError.notAProject) { try read(builder) }
    }

    @Test func refusesDamagedArchives() throws {
        let archive = DRPTestBuilder().archive()
        #expect(throws: ResolveProjectError.damaged) { try DRPImporter.read(archive.prefix(archive.count / 2), baseURL: nil) }
        var builder = DRPTestBuilder()
        builder.overrides["SeqContainer/0b6f0e2c-edit.xml"] = "<Sm2SequenceContainer><unclosed>"
        #expect(throws: ResolveProjectError.damaged) { try read(builder) }
        var corrupted = archive
        // project.xml's CRC in the central directory, whose entry has its
        // name 46 bytes in.
        let name = try #require(corrupted.range(of: Data("project.xml".utf8), options: .backwards))
        corrupted[name.lowerBound - 46 + 16] ^= 0xFF
        #expect(throws: ResolveProjectError.damaged) { try DRPImporter.read(corrupted, baseURL: nil) }
    }

    @Test func refusesAProjectWithNoTimelines() {
        var builder = DRPTestBuilder()
        builder.leaveOut = ["SeqContainer/0b6f0e2c-edit.xml", "SeqContainer/5d1c2a90-compound.xml", "SeqContainer/9e7d3b41-alt.xml"]
        #expect(throws: InterchangeError.noTimeline) { try read(builder) }
    }

    @Test func survivesBlobsThatDontDecode() throws {
        var builder = DRPTestBuilder()
        builder.overrides["MediaPool/Master/MpFolder.xml"] = builder.entries["MediaPool/Master/MpFolder.xml"]!
            .replacingOccurrences(of: "<Clip>", with: "<Clip>zz")
            .replacingOccurrences(of: "<FrameRate>", with: "<FrameRate>00")
        let project = try read(builder)
        // Without its frame rate the timeline is read at 24 fps, and the
        // report says so; without the media pool's paths, the timeline's.
        #expect(project.report.items.map(\.issue).contains(.setting(name: "Frame rate")))
        let camera = try #require(project.project.media.first { $0.name == "A001.mov" })
        #expect(project.mediaSources[camera.id] == URL(fileURLWithPath: "/Old/A001.mov"))
    }
}

/// A Resolve project read the way the apps read any project file.
struct DRPInterchangeTests {
    @Test func readsAProjectFileThroughInterchange() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Synthetic.drp")
        try DRPTestBuilder().archive().write(to: file)
        let imported = try ProjectInterchange.read(contentsOf: file)
        #expect(imported.name == "Edit")
        #expect(imported.report.format == .drp)
    }

    @Test func offersResolveProjectsForImport() {
        #expect(ProjectInterchange.importableTypes.contains(.resolveProject))
        #expect(UTType.resolveProject.identifier == "com.blackmagic-design.resolve.project")
        #expect(ProjectInterchange.importableTypes.contains(.resolveTimeline))
        #expect(UTType.resolveTimeline.identifier == "com.blackmagic-design.resolve.timeline")
    }

    /// A timeline export: a project's layout without the gallery.
    @Test func readsATimelineExport() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var builder = DRPTestBuilder()
        builder.leaveOut = ["Gallery.xml"]
        let file = folder.appending(path: "Edit.drt")
        try builder.archive().write(to: file)
        #expect(DRPImporter.isResolveArchive(builder.archive()))
        let imported = try ProjectInterchange.read(contentsOf: file)
        #expect(imported.name == "Edit")
        #expect(imported.report.format == .drp)
    }

    @Test func tellsResolveArchivesFromOtherArchives() throws {
        let other = try TestZip.archive([TestZip.File("projectData", "{}"), TestZip.File("project.xml", "<other/>")])
        #expect(!DRPImporter.isResolveArchive(other))
        #expect(!DRPImporter.isResolveArchive(Data("PK\u{3}\u{4}".utf8)))
        #expect(DRPImporter.isResolveArchive(DRPTestBuilder().archive()))
    }

    @Test func stillReadsXML() {
        #expect(throws: InterchangeError.unsupportedFormat) { try ProjectInterchange.read(Data("<html/>".utf8)) }
        #expect(throws: ResolveProjectError.damaged) { try ProjectInterchange.read(Data("PK\u{3}\u{4}".utf8)) }
    }
}
