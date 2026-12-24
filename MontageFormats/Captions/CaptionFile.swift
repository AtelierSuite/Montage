import CoreMedia
import Foundation
import MontageEngine
import UniformTypeIdentifiers

extension UTType {
    /// SubRip subtitles, `.srt`.
    public static let subRip = UTType(importedAs: "org.matroska.subrip", conformingTo: .plainText)
    /// Web Video Text Tracks, `.vtt`.
    public static let webVTT = UTType(importedAs: "org.w3.webvtt", conformingTo: .plainText)
}

/// The caption files Montage reads and writes: SubRip and WebVTT.
public enum CaptionFile: String, CaseIterable, Sendable {
    case srt, vtt

    public var contentType: UTType { self == .srt ? .subRip : .webVTT }

    public var title: String { self == .srt ? "SubRip (.srt)" : "WebVTT (.vtt)" }

    /// The kinds of file captions can be read from.
    public static let contentTypes: [UTType] = [.subRip, .webVTT]

    public enum ReadError: LocalizedError {
        case unreadableText
        case noCaptions

        public var errorDescription: String? {
            switch self {
            case .unreadableText: String(localized: "Captions.Error.UnreadableText", bundle: #bundle)
            case .noCaptions: String(localized: "Captions.Error.NoCaptions", bundle: #bundle)
            }
        }
    }

    // MARK: - Reading

    /// The captions in a file of either kind, to the nearest frame. Their
    /// words' formatting, and where they go, is left behind: captions share
    /// one style.
    public static func read(_ data: Data, frames: FrameTime) throws -> [Caption] {
        guard let text = decode(data) else { throw ReadError.unreadableText }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let isVTT = lines.first?.hasPrefix("WEBVTT") == true
        var captions: [Caption] = []
        var index = 0
        while index < lines.count {
            guard let times = times(in: lines[index]) else {
                // A comment or a style runs to the next blank line, and may have an arrow in it.
                if isVTT, ["NOTE", "STYLE", "REGION"].contains(where: { lines[index] == $0 || lines[index].hasPrefix($0 + " ") }) {
                    while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
                }
                index += 1
                continue
            }
            index += 1
            var words: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty, Self.times(in: lines[index]) == nil {
                words.append(lines[index])
                index += 1
            }
            // With no blank line between them, the next caption's number isn't this one's words.
            if index < lines.count, Self.times(in: lines[index]) != nil, let last = words.last, Int(last.trimmingCharacters(in: .whitespaces)) != nil {
                words.removeLast()
            }
            let text = plainText(words.joined(separator: "\n"), isVTT: isVTT)
            let start = frames.nearest(times.start), end = frames.nearest(times.end)
            guard !text.isEmpty, times.end > times.start else { continue }
            captions.append(Caption(
                timelineRange: CMTimeRange(start: start, end: max(end, start + frames.frameDuration)), text: text
            ))
        }
        guard !captions.isEmpty else { throw ReadError.noCaptions }
        return captions
    }

    /// Text in the encodings caption files are found in.
    private static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        if let text = String(data: data, encoding: .utf8) { return text }
        var converted: NSString?
        let encoding = NSString.stringEncoding(for: Data(data), encodingOptions: [
            .suggestedEncodingsKey: [String.Encoding.shiftJIS, .japaneseEUC, .windowsCP1252].map(\.rawValue),
        ], convertedString: &converted, usedLossyConversion: nil)
        return encoding == 0 ? nil : converted as String?
    }

    private static func times(in line: String) -> (start: CMTime, end: CMTime)? {
        guard let arrow = line.range(of: "-->") else { return nil }
        // Where a WebVTT caption goes follows its end.
        let end = line[arrow.upperBound...].split(whereSeparator: \.isWhitespace).first ?? ""
        guard let start = time(line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)), let end = time(String(end)) else { return nil }
        return (start, end)
    }

    /// `hh:mm:ss,mmm`, with a full stop in WebVTT, where hours are optional.
    private static func time(_ text: String) -> CMTime? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        let seconds = parts[parts.count - 1].split(whereSeparator: { $0 == "," || $0 == "." })
        guard (1...2).contains(seconds.count), let whole = Int64(seconds[0]), whole >= 0 else { return nil }
        var milliseconds: Int64 = 0
        if seconds.count == 2 {
            guard let value = Int64(seconds[1].prefix(3).padding(toLength: 3, withPad: "0", startingAt: 0)) else { return nil }
            milliseconds = value
        }
        var minutes: Int64 = 0
        for part in parts.dropLast() {
            guard let value = Int64(part), value >= 0, value < 1_000_000 else { return nil }
            minutes = minutes * 60 + value
        }
        guard whole < 1_000_000 else { return nil }
        return CMTime(value: (minutes * 60 + whole) * 1000 + milliseconds, timescale: 1000)
    }

    /// The words without their tags, or the `{\an8}` some SubRip files say
    /// where a caption goes with.
    private static func plainText(_ text: String, isVTT: Bool) -> String {
        var text = text.replacing(/<\/?[A-Za-z][^<>]*>|<\d[\d:.]*>/, with: "")
        if !isVTT { text = text.replacing(/\{\\[^{}]*\}/, with: "") }
        if isVTT {
            for (entity, character) in entities { text = text.replacingOccurrences(of: entity, with: character) }
        }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// `&amp;` last, so what it makes isn't read as another.
    private static let entities = [
        ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{A0}"), ("&lrm;", "\u{200E}"), ("&rlm;", "\u{200F}"), ("&amp;", "&"),
    ]

    // MARK: - Writing

    public func write(_ captions: [Caption]) -> Data {
        let blocks = captions.filter { !$0.text.isEmpty }.enumerated().map { index, caption in
            // A blank line would end the caption.
            let lines = caption.text.split(whereSeparator: \.isNewline).map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let range = caption.timelineRange
            let times = "\(timestamp(range.start)) --> \(timestamp(range.end))"
            switch self {
            case .srt:
                return "\(index + 1)\n\(times)\n\(lines.joined(separator: "\n"))\n"
            case .vtt:
                let escaped = lines.joined(separator: "\n").replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                return "\(times)\n\(escaped)\n"
            }
        }
        return Data(((self == .vtt ? ["WEBVTT\n"] : []) + blocks).joined(separator: "\n").utf8)
    }

    private func timestamp(_ time: CMTime) -> String {
        let milliseconds = Int64((time.seconds * 1000).rounded())
        return String(format: "%02lld:%02lld:%02lld%@%03lld", milliseconds / 3_600_000, milliseconds / 60_000 % 60,
                      milliseconds / 1000 % 60, self == .srt ? "," : ".", milliseconds % 1000)
    }
}
