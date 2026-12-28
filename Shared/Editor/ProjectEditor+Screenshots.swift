#if DEBUG
import CoreMedia
import Foundation
import MontageEngine

/// The App Store screenshots' staging, from `-ScreenshotTime <seconds>` and
/// `-ScreenshotSelect <text|shape|image|mosaic|narration>`.
extension ProjectEditor {
    func stageScreenshot() {
        let defaults = UserDefaults.standard
        let seconds = defaults.double(forKey: "ScreenshotTime")
        guard seconds > 0 else { return }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        playback.seek(to: time)
        guard let kind = defaults.string(forKey: "ScreenshotSelect") else { return }
        let candidates = project.tracks.reversed().flatMap { track in
            track.clips.filter { $0.timelineRange.containsTime(time) }.map { (track, $0) }
        }
        let texts = candidates.filter { $0.1.content.text != nil }
            .sorted { ($0.1.content.text?.style.fontSize.value ?? 0) > ($1.1.content.text?.style.fontSize.value ?? 0) }
        let match = (kind == "text" ? texts : candidates).first { track, clip in
            switch kind {
            case "text": clip.content.text != nil
            case "shape": clip.content.shape != nil
            case "image": project.mediaItem(id: clip.mediaID)?.kind == .image
            case "color": clip.effects.contains { if case .colorCorrection = $0.kind { true } else { false } }
            case "mosaic": clip.effects.contains { if case .mosaic = $0.kind { true } else { false } }
            case "narration": track.kind == .audio && !clip.effects.isEmpty
            default: false
            }
        }
        guard let (_, clip) = match else { return }
        select(clip.id)
        if kind == "mosaic" {
            timeline.editedMaskEffectID = clip.effects.first { if case .mosaic = $0.kind { true } else { false } }?.id
        }
    }
}
#endif
