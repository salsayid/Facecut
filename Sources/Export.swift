import AVFoundation
import CoreImage

struct Export {
    let clip: Clip
    let format: Format
    let detail: Detail
    let sample: Bool
    let destination: URL
    var duration: CMTime { sample ? CMTimeMinimum(clip.duration, CMTime(value: 5, timescale: 1)) : clip.duration }

    func run(progress: @escaping (Double) -> Void) async throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else {
            throw Failure("A file with that name already exists. Choose a new name to keep both files.")
        }
        let directory = destination.deletingLastPathComponent()
        let partial = directory.appendingPathComponent(".facecut-\(UUID().uuidString).mov")
        defer { try? fm.removeItem(at: partial) }
        let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("The video track is no longer available.")
        }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        let pixel = kCVPixelFormatType_32BGRA
        let source = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixel,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        source.alwaysCopiesSampleData = false
        let width = Int(clip.size.width), height = Int(clip.size.height)
        let settings: [String: Any] = [
            AVVideoCodecKey: format.codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw Failure("This encoder can’t handle \(clip.dimensions). Try another format.")
        }
        let target = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        target.mediaTimeScale = try await video.load(.naturalTimeScale)
        let buffers = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: target, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: pixel,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        guard reader.canAdd(source), writer.canAdd(target) else { throw Failure("Cannot connect the movie tracks.") }
        reader.add(source)
        writer.add(target)

        // Pass through compressed audio with its original timestamps and channel layout.
        var audio: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard let hint = try await track.load(.formatDescriptions).first else { throw Failure("Missing audio format.") }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw Failure("This audio format can’t be copied to MOV. Try a recording with AAC audio.")
            }
            reader.add(output)
            writer.add(input)
            audio.append((output, input))
        }
        try Task.checkCancellation()
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)
        guard writer.startWriting() else { throw writer.error ?? Failure("Couldn’t start the encoder.") }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else { throw reader.error ?? Failure("Couldn’t open the recording.") }
        guard let pool = buffers.pixelBufferPool else { throw Failure("No memory pool available for encoding.") }
        let matte = Matte(detail)
        let bounds = CGRect(origin: .zero, size: clip.size)
        var videoDone = false, frames = 0
        var lastUpdate = -1.0, lastDiskCheck = -1.0
        var lastWork = ProcessInfo.processInfo.systemUptime

        // Only pull a sample when its encoder has room. Drain audio alongside video to avoid
        // blocking one track behind another and release per-frame objects on every iteration.
        while !videoDone || !audio.isEmpty {
            try Task.checkCancellation()
            if writer.status == .failed { throw writer.error ?? Failure("The encoder stopped.") }
            if reader.status == .failed { throw reader.error ?? Failure("Cannot read a frame.") }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastDiskCheck > 1 {
                if let space = availableSpace(in: directory), space < 500_000_000 {
                    throw Failure("Less than 500 MB left on the destination drive. Choose a larger drive or try HEVC.")
                }
                lastDiskCheck = now
            }
            var worked = false
            try autoreleasepool {
                for i in audio.indices.reversed() {
                    let (output, input) = audio[i]
                    for _ in 0..<8 where input.isReadyForMoreMediaData {
                        worked = true
                        guard let sample = output.copyNextSampleBuffer() else {
                            input.markAsFinished()
                            audio.remove(at: i)
                            break
                        }
                        guard input.append(sample) else { throw writer.error ?? Failure("Audio copy failed.") }
                    }
                }
                guard !videoDone, target.isReadyForMoreMediaData else { return }
                worked = true
                guard let sample = source.copyNextSampleBuffer() else {
                    target.markAsFinished()
                    videoDone = true
                    return
                }
                guard let buffer = sample.imageBuffer else { throw Failure("Unreadable frame \(frames + 1).") }
                let image = CIImage(cvPixelBuffer: buffer).oriented(clip.rotation)
                guard image.extent.size == clip.size else { throw Failure("Frame dimensions changed during the recording.") }
                let cutout = try matte.cut(image)
                var result: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess, let result else {
                    throw Failure("Not enough memory to render this frame.")
                }
                matte.context.render(cutout, to: result, bounds: bounds, colorSpace: matte.color)
                let pts = sample.presentationTimeStamp
                guard buffers.append(result, withPresentationTime: pts) else {
                    throw writer.error ?? Failure("Couldn’t write frame \(frames + 1).")
                }
                frames += 1
                if now - lastUpdate > 0.25 {
                    progress(min(0.999, max(0, pts.seconds / duration.seconds)))
                    lastUpdate = now
                }
            }
            if worked { lastWork = ProcessInfo.processInfo.systemUptime }
            else {
                if now - lastWork > 120 { throw Failure("The encoder stopped responding. Try the other format.") }
                try await Task.sleep(nanoseconds: 3_000_000)
            }
        }
        guard reader.status == .completed, frames > 0 else { throw reader.error ?? Failure("Incomplete video read.") }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("Couldn’t finalize the movie.") }
        try Task.checkCancellation()
        let check = AVURLAsset(url: partial)
        guard let output = try await check.loadTracks(withMediaType: .video).first,
              try await output.load(.mediaCharacteristics).contains(.containsAlphaChannel),
              try await check.loadTracks(withMediaType: .audio).count == clip.audioCount else {
            throw Failure("The exported movie is missing transparency or audio. Try another codec.")
        }
        try Task.checkCancellation()
        try fm.moveItem(at: partial, to: destination)
        progress(1)
    }
}
