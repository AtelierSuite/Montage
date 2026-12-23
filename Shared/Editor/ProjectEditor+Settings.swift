import Foundation
import MontageEngine
import SwiftUI

extension ProjectEditor {
    /// Changes the project's frame size and rate, as one undo step.
    func changeSettings(_ settings: ProjectSettings) {
        perform(String(localized: "Action.ChangeProjectSettings")) { $0.changeSettings(settings) }
        timeline.suggestedSettings = nil
    }

    /// After clips are first put on an empty timeline, offers settings that
    /// match the first video among them, if the project's differ.
    func suggestMatchingSettings(after previous: Project) {
        guard previous.tracks.allSatisfy(\.clips.isEmpty) else { return }
        let video = project.tracks.lazy.flatMap(\.clips).compactMap { self.project.mediaItem(id: $0.mediaID) }
            .first { $0.kind == .video }
        guard let video, let settings = ProjectSettings(matching: video), settings != project.settings else { return }
        timeline.suggestedSettings = settings
    }
}

extension ProjectSettings {
    /// The size and rate, such as "3840 × 2160, 23.976 fps", and whether it's HDR.
    var summary: String {
        let rate = ProjectSettings.frameRates.min { abs($0.rate - frameRate) < abs($1.rate - frameRate) }?.rate ?? frameRate
        let summary = String(
            format: String(localized: "ProjectSettings.Summary"),
            Int(renderSize.width), Int(renderSize.height), rate.formatted(.number.precision(.fractionLength(0...3)))
        )
        return colorSpace.isHDR ? String(format: String(localized: "ProjectSettings.Summary.HDR"), summary) : summary
    }
}

extension ProjectColorSpace {
    var title: LocalizedStringKey {
        switch self {
        case .rec709: "ProjectSettings.ColorSpace.Rec709"
        case .hlg: "ProjectSettings.ColorSpace.HLG"
        }
    }
}
