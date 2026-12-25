import AVFoundation
import CoreMedia
import Foundation

/// Read-only technical facts about one local media file. Every field is optional
/// because containers and codecs may not expose it; callers must present an
/// explicit unavailable state instead of inventing a value.
public struct MediaInfo: Equatable, Sendable {
    public struct AudioFormat: Equatable, Sendable {
        public let codec: String?
        public let channels: Int?
        public let sampleRate: Double?

        public init(codec: String?, channels: Int?, sampleRate: Double?) {
            self.codec = codec
            self.channels = channels
            self.sampleRate = sampleRate
        }
    }

    public let url: URL
    public let fileExtension: String
    public let fileSizeBytes: Int64?
    public let duration: Double?
    /// Stored pixel dimensions, unaffected by rotation or manual transforms.
    public let encodedResolution: CGSize?
    /// Presentation dimensions after the track's preferred transform.
    public let displayResolution: CGSize?
    public let videoCodec: String?
    /// Nominal frame rate reported by AVFoundation. It is not proof of CFR.
    public let nominalFrameRate: Double?
    public let audio: AudioFormat?
    public let videoTrackCount: Int?
    public let audioTrackCount: Int?
    public let subtitleTrackCount: Int?
    /// Localized key describing a read failure, if the asset could not be read.
    public let error: String?

    public init(url: URL, fileExtension: String, fileSizeBytes: Int64?, duration: Double?,
                encodedResolution: CGSize?, displayResolution: CGSize?, videoCodec: String?,
                nominalFrameRate: Double?, audio: AudioFormat?, videoTrackCount: Int?,
                audioTrackCount: Int?, subtitleTrackCount: Int?, error: String?) {
        self.url = url
        self.fileExtension = fileExtension
        self.fileSizeBytes = fileSizeBytes
        self.duration = duration
        self.encodedResolution = encodedResolution
        self.displayResolution = displayResolution
        self.videoCodec = videoCodec
        self.nominalFrameRate = nominalFrameRate
        self.audio = audio
        self.videoTrackCount = videoTrackCount
        self.audioTrackCount = audioTrackCount
        self.subtitleTrackCount = subtitleTrackCount
        self.error = error
    }

    /// Reads metadata on demand with AVFoundation's asynchronous loaders. It never
    /// scans frames and stops between steps when the calling task is cancelled.
    public static func read(from url: URL) async -> MediaInfo {
        let standardized = url.standardizedFileURL
        let fileExtension = standardized.pathExtension.lowercased()
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: standardized.path)[.size] as? NSNumber)?.int64Value
        let asset = AVURLAsset(url: standardized)
        func failed(_ key: String) -> MediaInfo {
            MediaInfo(url: standardized, fileExtension: fileExtension, fileSizeBytes: fileSize, duration: nil,
                      encodedResolution: nil, displayResolution: nil, videoCodec: nil, nominalFrameRate: nil,
                      audio: nil, videoTrackCount: nil, audioTrackCount: nil, subtitleTrackCount: nil, error: key)
        }
        do {
            try Task.checkCancellation()
            let seconds = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            try Task.checkCancellation()

            var encoded: CGSize?
            var display: CGSize?
            var codec: String?
            var nominalRate: Double?
            if let track = videoTracks.first {
                let natural = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let nominal = try await track.load(.nominalFrameRate)
                let descriptions = try? await track.load(.formatDescriptions)
                try Task.checkCancellation()
                if natural.width.isFinite, natural.height.isFinite, natural.width > 0, natural.height > 0 {
                    let stored = CGSize(width: abs(natural.width), height: abs(natural.height))
                    encoded = stored
                    let transformed = stored.applying(transform)
                    let presented = CGSize(width: abs(transformed.width), height: abs(transformed.height))
                    display = presented.width > 0 && presented.height > 0 ? presented : stored
                }
                if nominal > 0, nominal.isFinite { nominalRate = Double(nominal) }
                if let first = descriptions?.first {
                    codec = formatName(for: CMFormatDescriptionGetMediaSubType(first))
                }
            }

            var audio: AudioFormat?
            if let track = audioTracks.first {
                let descriptions = try? await track.load(.formatDescriptions)
                try Task.checkCancellation()
                let codecName = descriptions?.first.flatMap { formatName(for: CMFormatDescriptionGetMediaSubType($0)) }
                var channels: Int?
                var sampleRate: Double?
                if let description = descriptions?.first,
                   let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    if stream.mChannelsPerFrame > 0 { channels = Int(stream.mChannelsPerFrame) }
                    if stream.mSampleRate > 0, stream.mSampleRate.isFinite { sampleRate = stream.mSampleRate }
                }
                audio = AudioFormat(codec: codecName, channels: channels, sampleRate: sampleRate)
            }

            var subtitleCount: Int?
            if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                subtitleCount = group.options.count
            }
            try Task.checkCancellation()
            return MediaInfo(url: standardized, fileExtension: fileExtension, fileSizeBytes: fileSize,
                             duration: seconds.isFinite && seconds > 0 ? seconds : nil,
                             encodedResolution: encoded, displayResolution: display, videoCodec: codec,
                             nominalFrameRate: nominalRate, audio: audio, videoTrackCount: videoTracks.count,
                             audioTrackCount: audioTracks.count, subtitleTrackCount: subtitleCount, error: nil)
        } catch is CancellationError {
            return failed("Unable to read media information.")
        } catch {
            return failed("Unable to read media information.")
        }
    }

    /// Human-readable codec name with the native FourCC, e.g. "H.264 (avc1)".
    public static func formatName(for code: FourCharCode) -> String? {
        let four = fourCC(code)
        guard !four.isEmpty else { return nil }
        let names: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC",
            "vp09": "VP9", "av01": "AV1", "mp4v": "MPEG-4 Video",
            "mjpa": "Motion JPEG", "mjpb": "Motion JPEG", "jpeg": "Motion JPEG",
            "apch": "Apple ProRes", "apcn": "Apple ProRes", "apcs": "Apple ProRes",
            "apco": "Apple ProRes", "ap4h": "Apple ProRes", "ap4x": "Apple ProRes",
            "mp4a": "AAC", "alac": "Apple Lossless", "ac-3": "AC-3", "ec-3": "E-AC-3",
            "opus": "Opus", "Opus": "Opus", "fLaC": "FLAC", "flac": "FLAC",
            ".mp3": "MP3", "lpcm": "Linear PCM", "sowt": "Linear PCM", "twos": "Linear PCM",
            "ima4": "IMA 4:1"
        ]
        if let name = names[four] { return "\(name) (\(four))" }
        return four
    }

    public static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff), UInt8((code >> 8) & 0xff), UInt8(code & 0xff)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .controlCharacters) ?? ""
    }

    /// Common display ratios first, then an exact reduced pixel ratio.
    public static func aspectRatioText(width: Double, height: Double) -> String? {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let ratio = width / height
        let common: [(Int, Int)] = [(16, 9), (4, 3), (3, 2), (21, 9), (1, 1), (5, 4),
                                    (9, 16), (3, 4), (2, 3), (9, 21), (4, 5)]
        for (w, h) in common where abs(ratio - Double(w) / Double(h)) < 0.01 {
            return "\(w):\(h)"
        }
        let roundedWidth = Int(width.rounded())
        let roundedHeight = Int(height.rounded())
        if roundedWidth > 0, roundedHeight > 0 {
            let divisor = greatestCommonDivisor(roundedWidth, roundedHeight)
            if divisor > 0, roundedWidth / divisor <= 100, roundedHeight / divisor <= 100 {
                return "\(roundedWidth / divisor):\(roundedHeight / divisor)"
            }
        }
        return String(format: "%.2f:1", ratio)
    }

    private static func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }
}
