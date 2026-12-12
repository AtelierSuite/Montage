import CoreMedia
import Foundation
import MontageEngine
@testable import MontageFormats
import Testing

struct ColorLUTPackageTests {
    private func project(clips: Int, lut: ColorLUT?) -> Project {
        var correction = ColorCorrection()
        correction.lut = lut
        let clips = (0..<clips).map { index in
            Clip(
                content: .text(TextContent("\(index)")), sourceRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
                timelineStart: CMTime(value: CMTimeValue(index), timescale: 1)
            )
        }.map { clip -> Clip in
            var clip = clip
            clip.effects = [Effect(.colorCorrection(correction))]
            return clip
        }
        return Project(tracks: [Track(kind: .video, clips: clips)])
    }

    private func roundTrip(_ wrapper: FileWrapper) throws -> FileWrapper {
        let url = URL.temporaryDirectory.appending(path: "MontageTests \(UUID().uuidString).montage")
        defer { try? FileManager.default.removeItem(at: url) }
        try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        return try FileWrapper(url: url, options: .immediate)
    }

    @Test func aTableIsSavedOnceHoweverManyClipsUseIt() throws {
        let lut = ColorLUT.identity(dimension: 17, name: "Warm") { SIMD3($0.x, $0.y * 0.9, $0.z * 0.8) }
        let project = project(clips: 5, lut: lut)
        let wrapper = try ProjectPackage.fileWrapper(for: project, existing: nil)

        let tables = try #require(wrapper.fileWrappers?[ProjectPackage.lutDirectoryName]?.fileWrappers)
        #expect(tables.keys.sorted() == [lut.digest])
        #expect(tables[lut.digest]?.regularFileContents == lut.data)
        let json = try #require(wrapper.fileWrappers?[ProjectPackage.projectFileName]?.regularFileContents)
        #expect(json.count < lut.data.count)
        #expect(!String(decoding: json, as: UTF8.self).contains("\"data\""))

        let read = try ProjectPackage.read(roundTrip(wrapper))
        #expect(read == project)
        #expect(read.tracks[0].clips.allSatisfy {
            if case .colorCorrection(let correction) = $0.effects.first?.kind { correction.lut?.data == lut.data } else { false }
        })
    }

    @Test func tablesNoLongerUsedAreTakenOut() throws {
        let first = ColorLUT.identity(dimension: 2, name: "A")
        let second = ColorLUT.identity(dimension: 3, name: "B")
        let saved = try ProjectPackage.fileWrapper(for: project(clips: 1, lut: first), existing: nil)
        let resaved = try ProjectPackage.fileWrapper(for: project(clips: 1, lut: second), existing: roundTrip(saved))
        #expect(resaved.fileWrappers?[ProjectPackage.lutDirectoryName]?.fileWrappers?.keys.sorted() == [second.digest])
        let cleared = try ProjectPackage.fileWrapper(for: project(clips: 1, lut: nil), existing: roundTrip(resaved))
        #expect(cleared.fileWrappers?[ProjectPackage.lutDirectoryName] == nil)
    }

    @Test func aVersionOneProjectWithTablesWrittenOutInFullStillOpens() throws {
        let lut = ColorLUT.identity(dimension: 4, name: "Old")
        var original = project(clips: 2, lut: lut)
        original.formatVersion = 1
        // Version 1 wrote every table out in full, as a plain encoder does.
        let json = try JSONEncoder().encode(original)
        #expect(json.count > lut.data.count * 2)

        let read = try ProjectPackage.decodeProject(from: json)
        #expect(read.formatVersion == Project.currentFormatVersion)
        #expect(read.tracks == original.tracks)
    }

    @Test func aMissingTableLeavesTheLookOff() throws {
        let lut = ColorLUT.identity(dimension: 2, name: "Gone")
        let wrapper = try ProjectPackage.fileWrapper(for: project(clips: 1, lut: lut), existing: nil)
        let json = try #require(wrapper.fileWrappers?[ProjectPackage.projectFileName]?.regularFileContents)
        let read = try ProjectPackage.decodeProject(from: json)
        guard case .colorCorrection(let correction) = read.tracks[0].clips[0].effects.first?.kind else {
            Issue.record("No colour correction")
            return
        }
        #expect(correction.lut == nil)
    }
}
