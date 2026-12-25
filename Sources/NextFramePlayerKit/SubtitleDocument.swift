import CoreFoundation
import Foundation

struct SubtitleCue: Equatable, Sendable {
    let start: Double
    let end: Double
    let text: String
}

/// Local text subtitles. Keep cue timing independent of the decoder and use
/// the confirmed native playback time, including seeks and frame stepping.
struct SubtitleDocument: Sendable {
    let cues: [SubtitleCue]
    private let maximumEnds: [Double]
    static let extensions = ["srt", "vtt", "ass", "ssa"]

    enum ReadError: Error { case unsupported, unreadable, noCues }

    init(data: Data, format: String) throws {
        try Task.checkCancellation()
        guard Self.extensions.contains(format.lowercased()) else { throw ReadError.unsupported }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let hasUTF16BOM = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        let source = hasUTF16BOM ? String(data: data, encoding: .utf16) :
            (String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb18030))
        guard let source else { throw ReadError.unreadable }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        let parsed = try ["ass", "ssa"].contains(format.lowercased()) ? Self.parseASS(normalized) : Self.parseTimedText(normalized)
        try Task.checkCancellation()
        cues = parsed.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        guard !cues.isEmpty else { throw ReadError.noCues }
        var latestEnd = 0.0
        maximumEnds = cues.map { cue in
            latestEnd = max(latestEnd, cue.end)
            return latestEnd
        }
    }

    func text(at time: Double) -> String? {
        guard time.isFinite, time >= 0 else { return nil }
        var low = 0, high = cues.count
        while low < high {
            let middle = low + (high - low) / 2
            if cues[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        var active: [String] = []
        var index = low - 1
        while index >= 0, maximumEnds[index] > time {
            if cues[index].end > time { active.append(cues[index].text) }
            index -= 1
        }
        return active.isEmpty ? nil : active.reversed().joined(separator: "\n")
    }

    private static func timestamp(_ raw: String) -> Double? {
        let parts = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 2 || parts.count == 3, let seconds = Double(parts.last!), seconds.isFinite,
              (0..<60).contains(seconds), let minutes = Double(parts[parts.count - 2]), minutes.isFinite,
              (0..<60).contains(minutes), minutes.rounded(.down) == minutes else { return nil }
        let hours = parts.count == 3 ? Double(parts[0]) : 0
        guard let hours, hours.isFinite, hours >= 0, hours.rounded(.down) == hours else { return nil }
        let time = hours * 3600 + minutes * 60 + seconds
        return time.isFinite ? time : nil
    }

    private static func parseTimedText(_ source: String) throws -> [SubtitleCue] {
        let lines = source.components(separatedBy: "\n")
        var result: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            try Task.checkCancellation()
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            index += 1
            if line == "NOTE" || line.hasPrefix("NOTE ") || line == "STYLE" || line == "REGION" {
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
                continue
            }
            guard let arrow = line.range(of: "-->") else { continue }
            let tail = line[arrow.upperBound...]
            guard !tail.contains("-->"), let start = timestamp(String(line[..<arrow.lowerBound])),
                  let endToken = tail.split(whereSeparator: \.isWhitespace).first,
                  let end = timestamp(String(endToken)), end > start else { continue }
            var contents: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                  !lines[index].contains("-->") {
                contents.append(lines[index])
                index += 1
            }
            if let cue = cue(start: start, end: end, text: contents.joined(separator: "\n")) { result.append(cue) }
        }
        return result
    }

    private static func parseASS(_ source: String) throws -> [SubtitleCue] {
        var inEvents = false
        var fields: [String] = []
        var result: [SubtitleCue] = []
        for raw in source.components(separatedBy: "\n") {
            try Task.checkCancellation()
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inEvents = line.lowercased() == "[events]"; continue }
            guard inEvents else { continue }
            if line.lowercased().hasPrefix("format:") {
                fields = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard line.lowercased().hasPrefix("dialogue:"), fields.last == "text", let startIndex = fields.firstIndex(of: "start"),
                  let endIndex = fields.firstIndex(of: "end") else { continue }
            let values = line.dropFirst(9).split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
            guard values.count == fields.count, let start = timestamp(String(values[startIndex])),
                  let end = timestamp(String(values[endIndex])), end > start else { continue }
            let text = String(values.last!).replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
            if let cue = cue(start: start, end: end, text: text) { result.append(cue) }
        }
        return result
    }

    private static func cue(start: Double, end: Double, text: String) -> SubtitleCue? {
        var plain = text
        if plain.contains("<") {
            plain = plain.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        }
        if plain.contains("&") {
            plain = plain.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        }
        plain = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : SubtitleCue(start: start, end: end, text: plain)
    }
}
