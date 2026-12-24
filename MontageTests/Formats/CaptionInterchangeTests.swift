import CoreGraphics
import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

/// Captions going out to other editors and coming back.
struct CaptionInterchangeTests {
    private func seconds(_ value: Int64, _ timescale: Int32 = 1) -> CMTime { CMTime(value: value, timescale: timescale) }

    /// Over a clip that starts partway into its media, a gap and the time
    /// after the last clip.
    private var project: Project {
        let item = MediaItem(name: "A.mov", kind: .video, location: .package(path: "Media/A.mov"), metadata: MediaMetadata(
            duration: seconds(20), naturalSize: CGSize(width: 1920, height: 1080), nominalFrameRate: 30
        ))
        let clip = Clip(mediaID: item.id, sourceRange: CMTimeRange(start: seconds(5), duration: seconds(4)), timelineStart: seconds(2))
        var project = Project(media: [item], tracks: [Track(kind: .video, clips: [clip])])
        project.captions.insert([
            Caption(timelineRange: CMTimeRange(start: .zero, duration: seconds(1)), text: "In a gap"),
            Caption(timelineRange: CMTimeRange(start: seconds(3), duration: seconds(5, 2)), text: "Two <lines>\n& more"),
            Caption(timelineRange: CMTimeRange(start: seconds(7), duration: seconds(1)), text: "Afterwards"),
        ])
        return project
    }

    private func contents(_ project: Project) -> [String] {
        project.captions.captions.map { "\($0.timelineRange.start.seconds) \($0.timelineRange.end.seconds) \($0.text)" }
    }

    private func roundTrip(_ project: Project, _ format: InterchangeFormat) throws -> Project {
        let data = format == .otio ? ProjectInterchange.otio(for: project, named: "Captions", mediaResolver: .none)
            : ProjectInterchange.fcpxml(for: project, named: "Captions", mediaResolver: .none)
        return try ProjectInterchange.read(data).project
    }

    @Test func finalCutBringsThemBack() throws {
        #expect(try contents(roundTrip(project, .fcpxml)) == contents(project))
    }

    @Test func openTimelineIOKeepsTheirLook() throws {
        var project = project
        project.captions.position = CGPoint(x: 0.5, y: 0.1)
        #expect(try roundTrip(project, .otio).captions == project.captions)
    }

    @Test func onlyOneLanguageIsImported() throws {
        let xml = """
        <fcpxml version="1.11"><resources><format id="r1" frameDuration="1/25s" width="1920" height="1080"/></resources>
        <project name="P"><sequence format="r1"><spine><gap offset="0s" start="3600s" duration="10s">
        <caption lane="1" offset="3601s" name="Hello" start="3600s" duration="2s" role="iTT?captionFormat=ITT.en"><text><text-style>Hel</text-style><text-style>lo</text-style></text></caption>
        <caption lane="2" offset="3601s" name="Bonjour" start="3600s" duration="2s" role="iTT?captionFormat=ITT.fr"><text><text-style>Bonjour</text-style></text></caption>
        </gap></spine></sequence></project></fcpxml>
        """
        let imported = try ProjectInterchange.read(Data(xml.utf8))
        #expect(contents(imported.project) == ["1.0 3.0 Hello"])
        #expect(imported.report.items.map(\.issue) == [.caption])
    }

    @Test func formatsWithoutThemSaySo() {
        func issues(_ format: InterchangeFormat, _ project: Project) -> [ExportReport.Issue] {
            ProjectInterchange.exportReport(for: project, as: format, mediaResolver: .none).items.map(\.issue)
                .filter { $0 != .missingMedia(file: "A.mov") }
        }
        var styled = project
        styled.captions.style.isItalic = true
        #expect(issues(.fcpxml, project).isEmpty)
        #expect(issues(.fcpxml, styled) == [.leftOut(.captionStyle)])
        #expect(issues(.otio, project) == [.montageOnly(.captions)])
        #expect(issues(.xmeml, project) == [.leftOut(.captions)])
        #expect(issues(.edl, project) == [.leftOut(.captions)])
    }
}
