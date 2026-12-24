@preconcurrency import AVFoundation
import CoreMedia

/// Captions as an MP4's subtitle track, in 3GPP timed text (`tx3g`): words
/// the player draws itself, and can turn off.
enum SubtitleTrack {
    /// A stretch of the track, with nothing to show between captions: the
    /// track has to be filled from end to end.
    struct Sample: Equatable {
        var range: CMTimeRange
        var text: String
    }

    static func samples(of captions: [Caption], in range: CMTimeRange) -> [Sample] {
        var samples: [Sample] = []
        var time = range.start
        for caption in captions {
            let shown = caption.timelineRange.intersection(range)
            guard shown.duration > .zero, shown.start >= time else { continue }
            if shown.start > time { samples.append(Sample(range: CMTimeRange(start: time, end: shown.start), text: "")) }
            samples.append(Sample(range: shown, text: caption.text))
            time = shown.end
        }
        if time < range.end { samples.append(Sample(range: CMTimeRange(start: time, end: range.end), text: "")) }
        return samples
    }

    static func formatDescription(size: CGSize) throws -> CMFormatDescription {
        let height = Int32(max(size.height * 0.15, 40))
        let extensions: [CFString: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor: [
                kCMTextFormatDescriptionColor_Red: 0, kCMTextFormatDescriptionColor_Green: 0,
                kCMTextFormatDescriptionColor_Blue: 0, kCMTextFormatDescriptionColor_Alpha: 0,
            ],
            kCMTextFormatDescriptionExtension_DefaultTextBox: [
                kCMTextFormatDescriptionRect_Top: Int32(size.height) - height, kCMTextFormatDescriptionRect_Left: 0,
                kCMTextFormatDescriptionRect_Bottom: Int32(size.height), kCMTextFormatDescriptionRect_Right: Int32(size.width),
            ],
            kCMTextFormatDescriptionExtension_DefaultStyle: [
                kCMTextFormatDescriptionStyle_StartChar: 0, kCMTextFormatDescriptionStyle_EndChar: 0,
                kCMTextFormatDescriptionStyle_Font: 1, kCMTextFormatDescriptionStyle_FontFace: 0,
                kCMTextFormatDescriptionStyle_FontSize: max(Int(size.height * 0.05), 12),
                kCMTextFormatDescriptionStyle_ForegroundColor: [
                    kCMTextFormatDescriptionColor_Red: 255, kCMTextFormatDescriptionColor_Green: 255,
                    kCMTextFormatDescriptionColor_Blue: 255, kCMTextFormatDescriptionColor_Alpha: 255,
                ],
            ] as [CFString: Any],
            kCMTextFormatDescriptionExtension_HorizontalJustification: kCMTextJustification_centered,
            kCMTextFormatDescriptionExtension_VerticalJustification: kCMTextJustification_bottom_right,
            kCMTextFormatDescriptionExtension_FontTable: ["1": "Sans-Serif"],
        ]
        var description: CMFormatDescription?
        let status = CMFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Subtitle, mediaSubType: kCMSubtitleFormatType_3GText,
            extensions: extensions as CFDictionary, formatDescriptionOut: &description
        )
        guard let description else { throw ExportError.encoderFailed(status) }
        return description
    }

    /// A sample's bytes: how long the words are, then the words.
    static func data(for text: String) -> Data {
        var bytes = Data(text.utf8)
        if bytes.count > Int(UInt16.max) { bytes = Data(text.prefix(Int(UInt16.max) / 4).utf8) }
        return withUnsafeBytes(of: UInt16(bytes.count).bigEndian) { Data($0) } + bytes
    }

    static func sampleBuffer(for sample: Sample, format: CMFormatDescription) throws -> CMSampleBuffer {
        let data = data(for: sample.text)
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block else { throw ExportError.encoderFailed(status) }
        status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard status == noErr else { throw ExportError.encoderFailed(status) }
        return try CMSampleBuffer(
            dataBuffer: block, formatDescription: format, numSamples: 1,
            sampleTimings: [CMSampleTimingInfo(duration: sample.range.duration, presentationTimeStamp: sample.range.start,
                                               decodeTimeStamp: .invalid)],
            sampleSizes: [data.count]
        )
    }
}
