import CoreMedia
import Foundation

/// A word, or a piece of a sentence, and when it's said on the timeline.
public struct SpokenWord: Equatable, Sendable {
    /// As it's written, with any space or punctuation around it.
    public var text: String
    public var timeRange: CMTimeRange

    public init(text: String, timeRange: CMTimeRange) {
        self.text = text
        self.timeRange = timeRange
    }
}

/// Cuts speech into captions short enough to read: at the end of a sentence,
/// at a pause, and before one gets too long.
public enum SpokenCaptions {
    /// About two lines of Latin text, or of half as many wide characters.
    static let longestWidth = 64
    static let longestDuration = 6.0
    /// A quiet this long starts a new caption.
    static let pause = 0.8
    /// How long the shortest caption stays, if there's room.
    static let shortestDuration = 1.0

    public static func captions(from words: [SpokenWord], frames: FrameTime) -> [Caption] {
        var lines: [[SpokenWord]] = []
        for word in words where !word.text.isEmpty && word.timeRange.duration.isNumeric {
            guard let line = lines.last, let first = line.first, let last = line.last else {
                lines.append([word])
                continue
            }
            let isFull = width(of: line.map(\.text).joined() + word.text) > longestWidth
                || (word.timeRange.end - first.timeRange.start).seconds > longestDuration
            let isApart = (word.timeRange.start - last.timeRange.end).seconds > pause || endsSentence(last.text)
            // Punctuation written on its own stays with what it ends.
            if (isFull || isApart) && word.text.contains(where: { $0.isLetter || $0.isNumber }) {
                lines.append([word])
            } else {
                lines[lines.count - 1].append(word)
            }
        }

        var captions: [Caption] = []
        for (index, line) in lines.enumerated() {
            let text = line.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var start = frames.floor(line[0].timeRange.start)
            if let previous = captions.last { start = max(start, previous.timelineRange.end) }
            var end = max(frames.nearest(line[line.count - 1].timeRange.end), start + CMTime(seconds: shortestDuration, preferredTimescale: 600))
            if index + 1 < lines.count { end = min(end, lines[index + 1][0].timeRange.start) }
            end = max(frames.floor(end), start + frames.frameDuration)
            captions.append(Caption(timelineRange: CMTimeRange(start: start, end: end), text: text))
        }
        return captions
    }

    private static func endsSentence(_ text: String) -> Bool {
        let closers = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’」』）)"))
        guard let last = text.trimmingCharacters(in: closers).last else { return false }
        return ".?!。？！…".contains(last)
    }

    /// In half-width characters.
    private static func width(of text: String) -> Int {
        text.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
    }

    private static func isWide(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return (0x1100...0x115F).contains(scalar) || (0x2E80...0xA4CF).contains(scalar) || (0xAC00...0xD7A3).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar) || (0xFF00...0xFF60).contains(scalar) || (0x20000...0x3FFFD).contains(scalar)
    }
}
