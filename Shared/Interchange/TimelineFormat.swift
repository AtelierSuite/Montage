import MontageFormats
import SwiftUI
import UniformTypeIdentifiers

/// The formats another editor reads a timeline in.
enum TimelineFormat: CaseIterable, Hashable {
    case fcpxml
    case xmeml
    case edl
    case otio
    case otioz

    var title: String {
        switch self {
        case .fcpxml: "Final Cut Pro XML"
        case .xmeml: "Final Cut Pro 7 XML"
        case .edl: "EDL"
        case .otio: "OpenTimelineIO"
        case .otioz: String(localized: "Export.Timeline.OTIOZ")
        }
    }

    var footer: LocalizedStringKey {
        switch self {
        case .fcpxml: "Export.Timeline.FCPXML.Footer"
        case .xmeml: "Export.Timeline.XMEML.Footer"
        case .edl: "Export.Timeline.EDL.Footer"
        case .otio: "Export.Timeline.OTIO.Footer"
        case .otioz: "Export.Timeline.OTIOZ.Footer"
        }
    }

    var contentType: UTType {
        switch self {
        case .fcpxml: .fcpxml
        case .xmeml: .xml
        case .edl: .edl
        case .otio: .otio
        case .otioz: .otioz
        }
    }

    var fileExtension: String {
        switch self {
        case .fcpxml: "fcpxml"
        case .xmeml: "xml"
        case .edl: "edl"
        case .otio: "otio"
        case .otioz: "otioz"
        }
    }

    /// The format whose report says what's left out.
    var reported: InterchangeFormat {
        switch self {
        case .fcpxml: .fcpxml
        case .xmeml: .xmeml
        case .edl: .edl
        case .otio, .otioz: .otio
        }
    }
}
