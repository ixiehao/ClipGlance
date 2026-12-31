import Foundation

public struct HostFrameSelection {
    public let source: URL
    public let frameIndex: Int
    public let sourceSeconds: Double
    public let relativeSeconds: Double
    public let width: Int
    public let height: Int
    public let duration: Double
    public let pixels: Data
}

/// Reads the original file only. The first source tick is retained as the
/// offset between libmpv's transport zero and the host's relative seconds.
public struct SourceTimelineProbe {
    // Lock protects only the ownership of this probe's Process. Cancellation
    // can terminate that process even if stdout is blocked waiting for EOF.
    private final class ProbeControl: @unchecked Sendable {
        private let lock=NSLock()
        private var process:Process?
        private var cancelled=false
        func start(_ child:Process)throws{
            lock.lock();defer{lock.unlock()}
            guard !cancelled else{throw BackendError.superseded}
            try child.run()
            process=child
        }
        func finish(){
            lock.lock();process=nil;lock.unlock()
        }
        func cancel(){
            lock.lock();defer{lock.unlock()}
            cancelled=true
            if let process,process.isRunning{process.terminate()}
        }
        var isCancelled:Bool{lock.lock();defer{lock.unlock()};return cancelled}
    }
    private struct Output: Decodable {
        struct Stream: Decodable { let time_base: String }
        struct Frame: Decodable { let best_effort_timestamp: Int64?; let duration: Int64?; let pkt_duration: Int64? }
        let frames: [Frame]; let streams: [Stream]
    }
    public static func read(_ source: URL, ffprobe: URL) async throws -> FrameTimeline {
        guard source.isFileURL, ffprobe.isFileURL,
              FileManager.default.isReadableFile(atPath: source.path),
              FileManager.default.isExecutableFile(atPath: ffprobe.path) else { throw BackendError.invalidInput }
        let control=ProbeControl()
        let work=Task.detached(priority: .userInitiated) {
            let process = Process()
            let stdout = Pipe()
            process.executableURL = ffprobe
            process.arguments = ["-v", "error", "-protocol_whitelist", "file,pipe", "-select_streams", "v:0", "-show_frames", "-show_streams",
                                 "-show_entries", "frame=best_effort_timestamp,duration,pkt_duration:stream=time_base", "-of", "json", source.path]
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try control.start(process)
            defer{control.finish()}
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, !Task.isCancelled, !control.isCancelled else { throw BackendError.invalidTimeline }
            let parsed = try JSONDecoder().decode(Output.self, from: data)
            let base = parsed.streams.first?.time_base.split(separator: "/").compactMap { Int64($0) } ?? []
            guard base.count == 2, base[0] > 0, base[1] > 0,
                  let last = parsed.frames.last, let lastTick = last.best_effort_timestamp,
                  let duration = last.duration ?? last.pkt_duration, duration > 0 else { throw BackendError.invalidTimeline }
            let (endTick, overflow) = lastTick.addingReportingOverflow(duration)
            guard !overflow else { throw BackendError.invalidTimeline }
            let end = Double(endTick) * Double(base[0]) / Double(base[1])
            return try FrameTimeline(ticks: parsed.frames.map(\.best_effort_timestamp), numerator: base[0], denominator: base[1], end: end)
        }
        return try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{control.cancel();work.cancel()})
    }
}
