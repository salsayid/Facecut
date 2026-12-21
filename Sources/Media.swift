import AVFoundation
import CoreImage
import Vision

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Format: String, CaseIterable {
    case proRes = "ProRes 4444"
    case hevc = "HEVC with alpha"
    var codec: AVVideoCodecType { self == .proRes ? .proRes4444 : .hevcWithAlpha }
}

enum Detail: String, CaseIterable {
    case accurate = "Fine edges"
    case balanced = "Faster"
}

func timestamp(_ seconds: Double) -> String {
    let sec = Int(max(0, seconds))
    return String(format: "%d:%02d:%02d", sec/3600, sec/60%60, sec%60)
}

func bytesText(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}

func availableSpace(in directory: URL) -> Int64? {
    guard let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]) else { return nil }
    return values.volumeAvailableCapacity.map(Int64.init)
}

struct Clip {
    let url: URL
    let duration: CMTime
    let size: CGSize
    let rotation: CGImagePropertyOrientation
    let fps: Double
    let audioCount: Int
    let fileSize: Int64
    var seconds: Double { duration.seconds }
    var dimensions: String { "\(Int(size.width)) × \(Int(size.height))" }

    static func inspect(_ url: URL) async throws -> Clip {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("No readable video track. Try a camera MOV or MP4 with H.264 or HEVC.")
        }
        let duration = try await asset.load(.duration)
        let (raw, t, rate, readable) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .isDecodable)
        guard readable, duration.seconds.isFinite, duration.seconds > 0, raw.width > 0, raw.height > 0 else {
            throw Failure("macOS can’t decode this recording. Try an H.264 or HEVC MOV or MP4.")
        }
        let orientation: CGImagePropertyOrientation
        switch (Int(t.a.rounded()), Int(t.b.rounded()), Int(t.c.rounded()), Int(t.d.rounded())) {
        case (0,1,-1,0): orientation = .right
        case (0,-1,1,0): orientation = .left
        case (-1,0,0,-1): orientation = .down
        case (-1,0,0,1): orientation = .upMirrored
        case (1,0,0,-1): orientation = .downMirrored
        case (0,1,1,0): orientation = .leftMirrored
        case (0,-1,-1,0): orientation = .rightMirrored
        case (1,0,0,1): orientation = .up
        default: throw Failure("This movie has a custom transform. Export a flattened camera clip first.")
        }
        let rect = CGRect(origin: .zero, size: raw).applying(t)
        let size = CGSize(width: rect.width.rounded(), height: rect.height.rounded())
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return Clip(url: url, duration: duration, size: size, rotation: orientation,
                    fps: rate > 0 ? Double(rate) : 30, audioCount: audio.count, fileSize: Int64(bytes))
    }

    // Approximate target at 1080p30, before alpha and audio. Content changes actual size.
    func estimate(seconds: Double) -> Int64 {
        let scale = size.width * size.height / (1920 * 1080) * fps / 30
        return Int64(min(9e18, seconds * scale * 330_000_000 / 8))
    }
}

final class Matte {
    private let sequence = VNSequenceRequestHandler()
    private let request = VNGeneratePersonSegmentationRequest()
    let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    let color = CGColorSpace(name: CGColorSpace.itur_709)!

    init(_ detail: Detail) {
        request.qualityLevel = detail == .accurate ? .accurate : .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    func cut(_ image: CIImage) throws -> CIImage {
        try sequence.perform([request], on: image)
        guard let buffer = request.results?.first?.pixelBuffer else {
            throw Failure("Vision couldn’t generate a person mask for this frame.")
        }
        let low = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        let scale = CGAffineTransform(scaleX: image.extent.width / low.extent.width,
                                      y: image.extent.height / low.extent.height)
        let mask = low.clampedToExtent().transformed(by: scale).cropped(to: image.extent)
        return image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: image.extent)
        ]).cropped(to: image.extent)
    }

    static func preview(_ clip: Clip, at seconds: Double, detail: Detail) async throws -> (CGImage, CGImage) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let time = CMTime(seconds: min(seconds, max(0,clip.seconds - 1/clip.fps)), preferredTimescale: 60000)
        let (frame, _) = try await generator.image(at: time)
        try Task.checkCancellation()
        let matte = Matte(detail)
        let image = try matte.cut(CIImage(cgImage: frame))
        guard let cutout = matte.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: matte.color) else {
            throw Failure("Couldn’t render the preview.")
        }
        return (frame, cutout)
    }
}
