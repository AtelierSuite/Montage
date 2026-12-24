import CoreMedia
import Foundation
import MontageEngine

/// Everything an interchange export couldn't write as it is, so nothing is
/// dropped without the user being told.
public struct ExportReport: Equatable, Sendable {
    /// One thing that didn't go out as it was.
    public struct Item: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var issue: Issue
        public var clipName: String?
        /// Where on the timeline, if it has a place there.
        public var time: CMTime?

        public init(_ issue: Issue, clipName: String? = nil, time: CMTime? = nil) {
            self.issue = issue
            self.clipName = clipName
            self.time = time
        }

        public static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.issue == rhs.issue && lhs.clipName == rhs.clipName && lhs.time == rhs.time
        }
    }

    public enum Category: String, Sendable, CaseIterable {
        /// Not in the file at all.
        case leftOut
        /// In the file for Montage to read back, but not for other apps.
        case montageOnly
        /// In the file, but not exactly as it was.
        case changed
        /// Media whose file wasn't found, which other apps won't find either.
        case missingMedia
    }

    /// Something of a project's that a format may have no place for.
    public enum Element: Equatable, Sendable {
        case shape, text, emptyText
        case transform, crop, cropSoftness, fit, opacity, blendMode, volume, audioFades, pitch, speedRamp
        case effect(name: String)
        case mask(effect: String)
        case transition(name: String)
        case trackLock(track: String)
        case trackSolo(track: String)
        case captions, captionStyle
    }

    public enum Issue: Equatable, Sendable {
        case leftOut(Element)
        /// A clip on a track the format has no room for.
        case extraTrack
        /// A clip on a hidden or muted track, where the format has no such state.
        case disabledTrack
        case montageOnly(Element)
        /// A changing value written as the one it starts at.
        case flattened(Element)
        /// Keyframes whose easing the format only comes close to.
        case easing
        /// A transition other apps see as a dissolve.
        case shownAsDissolve(name: String)
        /// Fades in and out written as keyframes of the volume.
        case fadesAsKeyframes
        /// A picture stretched to the frame, written fitted in it.
        case stretchedToFit
        /// A clip whose speed changes through it, written at a steady one.
        case steadySpeed
        case missingMedia(file: String)

        public var category: Category {
            switch self {
            case .leftOut, .extraTrack, .disabledTrack: .leftOut
            case .montageOnly: .montageOnly
            case .flattened, .easing, .shownAsDissolve, .fadesAsKeyframes, .stretchedToFit, .steadySpeed: .changed
            case .missingMedia: .missingMedia
            }
        }

        /// What happened, in a sentence.
        public var message: String {
            switch self {
            case .leftOut(let element):
                String(format: String(localized: "Interchange.Export.LeftOut", bundle: #bundle), element.name)
            case .extraTrack:
                String(localized: "Interchange.Export.ExtraTrack", bundle: #bundle)
            case .disabledTrack:
                String(localized: "Interchange.Export.DisabledTrack", bundle: #bundle)
            case .montageOnly(let element):
                String(format: String(localized: "Interchange.Export.MontageOnly", bundle: #bundle), element.name)
            case .flattened(let element):
                String(format: String(localized: "Interchange.Export.Flattened", bundle: #bundle), element.name)
            case .easing:
                String(localized: "Interchange.Export.Easing", bundle: #bundle)
            case .shownAsDissolve(let name):
                String(format: String(localized: "Interchange.Export.ShownAsDissolve", bundle: #bundle), name)
            case .fadesAsKeyframes:
                String(localized: "Interchange.Export.FadesAsKeyframes", bundle: #bundle)
            case .stretchedToFit:
                String(localized: "Interchange.Export.StretchedToFit", bundle: #bundle)
            case .steadySpeed:
                String(localized: "Interchange.Export.SteadySpeed", bundle: #bundle)
            case .missingMedia(let file):
                String(format: String(localized: "Interchange.Export.MissingMedia", bundle: #bundle), file)
            }
        }
    }

    /// The format the project was written as.
    public var format: InterchangeFormat
    public var items: [Item]

    public init(format: InterchangeFormat, items: [Item] = []) {
        self.format = format
        self.items = items
    }

    public var isEmpty: Bool { items.isEmpty }

    public func items(in category: Category) -> [Item] {
        items.filter { $0.issue.category == category }
    }

    mutating func add(_ issue: Issue, clipName: String? = nil, time: CMTime? = nil) {
        items.append(Item(issue, clipName: clipName, time: time))
    }
}

extension ExportReport.Element {
    /// What the report calls it.
    public var name: String {
        switch self {
        case .shape: String(localized: "Interchange.Element.Shape", bundle: #bundle)
        case .text: String(localized: "Interchange.Element.Text", bundle: #bundle)
        case .emptyText: String(localized: "Interchange.Element.EmptyText", bundle: #bundle)
        case .transform: String(localized: "Interchange.Element.Transform", bundle: #bundle)
        case .crop: String(localized: "Interchange.Element.Crop", bundle: #bundle)
        case .cropSoftness: String(localized: "Interchange.Element.CropSoftness", bundle: #bundle)
        case .fit: String(localized: "Interchange.Element.Fit", bundle: #bundle)
        case .opacity: String(localized: "Interchange.Element.Opacity", bundle: #bundle)
        case .blendMode: String(localized: "Interchange.Element.BlendMode", bundle: #bundle)
        case .volume: String(localized: "Interchange.Element.Volume", bundle: #bundle)
        case .audioFades: String(localized: "Interchange.Element.AudioFades", bundle: #bundle)
        case .pitch: String(localized: "Interchange.Element.Pitch", bundle: #bundle)
        case .speedRamp: String(localized: "Interchange.Element.SpeedRamp", bundle: #bundle)
        case .captions: String(localized: "Interchange.Element.Captions", bundle: #bundle)
        case .captionStyle: String(localized: "Interchange.Element.CaptionStyle", bundle: #bundle)
        case .effect(let name), .transition(let name): name
        case .mask(let effect): String(format: String(localized: "Interchange.Element.Mask", bundle: #bundle), effect)
        case .trackLock(let track): String(format: String(localized: "Interchange.Element.TrackLock", bundle: #bundle), track)
        case .trackSolo(let track): String(format: String(localized: "Interchange.Element.TrackSolo", bundle: #bundle), track)
        }
    }
}

extension Effect.Kind {
    /// The effect's name, for reports.
    var reportName: String {
        switch self {
        case .colorCorrection: String(localized: "Interchange.Effect.ColorCorrection", bundle: #bundle)
        case .mosaic: String(localized: "Interchange.Effect.Mosaic", bundle: #bundle)
        case .gain: String(localized: "Interchange.Effect.Gain", bundle: #bundle)
        case .pan: String(localized: "Interchange.Effect.Pan", bundle: #bundle)
        case .equalizer: String(localized: "Interchange.Effect.Equalizer", bundle: #bundle)
        case .delay: String(localized: "Interchange.Effect.Delay", bundle: #bundle)
        case .reverb: String(localized: "Interchange.Effect.Reverb", bundle: #bundle)
        case .unsupported(let effect): effect.name
        }
    }
}
