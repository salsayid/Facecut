import AVFoundation
import AppKit

// Run with a short, well-lit clip containing a person, visible background and audio.
@main struct Smoke {
    static func check(_ url: URL, clip: Clip, duration: Double) async throws {
        let result = try await Clip.inspect(url)
        guard abs(result.seconds - duration) < 0.1, clip.size == result.size,
              result.audioCount == clip.audioCount, result.audioCount > 0 else {
            throw Failure("Incorrect size, audio count or duration: \(result)")
        }
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading() else { throw Failure("Decode failed") }
        var frames = 0, both = 0
        while let sample = output.copyNextSampleBuffer(), let buffer = sample.imageBuffer {
            frames += 1
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let strideBytes = CVPixelBufferGetBytesPerRow(buffer)
            var opaque = 0, clear = 0
            for y in stride(from: 0, to: CVPixelBufferGetHeight(buffer), by: 8) {
                for x in stride(from: 0, to: CVPixelBufferGetWidth(buffer), by: 8) {
                    let alpha = base[y * strideBytes + x * 4 + 3]
                    if alpha < 10 { clear += 1 }
                    if alpha > 245 { opaque += 1 }
                }
            }
            if clear > 10 && opaque > 10 { both += 1 }
        }
        print("Decoded \(frames) frames, \(both) with foreground and transparency, \(result.dimensions), \(result.seconds)s")
        guard reader.status == .completed, both > 0 else { throw Failure("No usable alpha") }
    }

    static func run(_ source: URL, in folder: URL) async throws {
        let clip = try await Clip.inspect(source)
        print("Input", clip)
        _ = try await Matte.preview(clip, at: 0, detail: .accurate)
        for format in Format.allCases {
            let dest = folder.appendingPathComponent("\(format.rawValue).mov")
            let job = Export(clip: clip, format: format, detail: format == .proRes ? .accurate : .balanced,
                             sample: format == .hevc, destination: dest)
            try await job.run { _ in }
            try await check(dest, clip: clip, duration: job.duration.seconds)
            do {
                try await job.run { _ in }
                throw Failure("Existing file was overwritten")
            } catch let error as Failure where error.message.contains("already exists") {}
        }
        let dest = folder.appendingPathComponent("cancel.mov")
        let job = Export(clip: clip, format: .proRes, detail: .balanced, sample: false, destination: dest)
        let task = Task {
            try await job.run { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do { try await task.value; throw Failure("Expected cancellation") } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard !files.contains(where: { $0.hasPrefix(".facecut-") || $0 == "cancel.mov" }) else {
            throw Failure("Cancellation left a partial file")
        }
    }

    static func main() async {
        #if WINDOW_TEST
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        let source = folder.appendingPathComponent("large.mov")
        freopen(folder.appendingPathComponent("result.log").path,"w",stdout)
        setbuf(stdout,nil)
        #else
        guard CommandLine.arguments.count == 2 else { print("Pass a short facecam movie with audio."); exit(1) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        #endif
        do {
            try await run(source, in: folder)
            print("PASS")
        } catch {
            print("FAIL",error)
            exit(1)
        }
    }
}
