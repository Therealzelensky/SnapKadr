import AVFoundation
import Foundation

struct HubFittedMedia {
    var url: URL
    var mime: String
}

/// Сжимает запись так, чтобы она влезла в лимит Hub. Оригинал не меняется.
enum HubMediaShrinker {
    enum Failure: Error {
        case noMedia
        case stillTooLarge(Int)
        case exportFailed(String)
    }

    static func fit(_ source: URL, maxBytes: Int) async throws -> HubFittedMedia {
        let asset = AVURLAsset(url: source)
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let url = try await shrinkVideo(asset: asset, track: video, maxBytes: maxBytes)
            return HubFittedMedia(url: url, mime: "video/mp4")
        }
        if try await asset.loadTracks(withMediaType: .audio).first != nil {
            let url = try await HubAudioTranscoder.compact(source)
            let size = fileSize(url)
            if size > maxBytes {
                try? FileManager.default.removeItem(at: url)
                throw Failure.stillTooLarge(size)
            }
            return HubFittedMedia(url: url, mime: "audio/mp4")
        }
        throw Failure.noMedia
    }

    private static func shrinkVideo(
        asset: AVURLAsset,
        track: AVAssetTrack,
        maxBytes: Int
    ) async throws -> URL {
        let duration = try await asset.load(.duration).seconds
        guard duration > 0 else { throw Failure.exportFailed("пустая длительность") }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let (width, height) = scaledSize(
            width: Int(abs(natural.width).rounded()),
            height: Int(abs(natural.height).rounded()),
            maxEdge: 1280
        )
        guard width >= 2, height >= 2 else { throw Failure.exportFailed("размер кадра") }

        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        var bitrate = targetBitrate(duration: duration, maxBytes: maxBytes)
        var lastSize = Int.max
        for _ in 0..<3 {
            let url = try await encode(
                asset: asset,
                video: track,
                audio: audioTrack,
                width: width,
                height: height,
                transform: transform,
                bitrate: bitrate
            )
            let size = fileSize(url)
            if size <= maxBytes { return url }
            try? FileManager.default.removeItem(at: url)
            lastSize = size
            bitrate = max(40_000, bitrate / 2)
        }
        throw Failure.stillTooLarge(lastSize)
    }

    private static func encode(
        asset: AVURLAsset,
        video: AVAssetTrack,
        audio: AVAssetTrack?,
        width: Int,
        height: Int,
        transform: CGAffineTransform,
        bitrate: Int
    ) async throws -> URL {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("hub-video-\(UUID().uuidString).mp4")

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw Failure.exportFailed("reader rejects video") }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        if let audio {
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100,
            ])
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw Failure.exportFailed("writer rejects video") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: 64_000,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard reader.startReading() else {
            throw Failure.exportFailed(reader.error?.localizedDescription ?? "startReading")
        }
        guard writer.startWriting() else {
            throw Failure.exportFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let queue = DispatchQueue(label: "com.snapkadr.hub.video-fit")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                var videoDone = false
                var audioDone = audioInput == nil
                while !videoDone || !audioDone {
                    var progressed = false
                    if !videoDone, videoInput.isReadyForMoreMediaData {
                        progressed = true
                        if let sample = videoOutput.copyNextSampleBuffer() {
                            if !videoInput.append(sample) {
                                continuation.resume(throwing: Failure.exportFailed("append video"))
                                return
                            }
                        } else {
                            videoInput.markAsFinished()
                            videoDone = true
                        }
                    }
                    if !audioDone, let audioInput, let audioOutput, audioInput.isReadyForMoreMediaData {
                        progressed = true
                        if let sample = audioOutput.copyNextSampleBuffer() {
                            if !audioInput.append(sample) {
                                continuation.resume(throwing: Failure.exportFailed("append audio"))
                                return
                            }
                        } else {
                            audioInput.markAsFinished()
                            audioDone = true
                        }
                    }
                    if !progressed {
                        Thread.sleep(forTimeInterval: 0.002)
                    }
                }
                continuation.resume()
            }
        }

        if reader.status == .failed {
            try? FileManager.default.removeItem(at: output)
            throw Failure.exportFailed(reader.error?.localizedDescription ?? "reader")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw Failure.exportFailed(writer.error?.localizedDescription ?? "writer \(writer.status.rawValue)")
        }
        return output
    }

    private static func targetBitrate(duration: Double, maxBytes: Int) -> Int {
        // Запас под контейнер и AAC: на длинных записях 0.85 давал ~400 МБ,
        // и медленный канал рвал загрузку. Цель около половины лимита Hub.
        let budget = Double(maxBytes) * 0.55
        let rate = Int(budget * 8.0 / duration)
        return min(max(rate, 80_000), 6_000_000)
    }

    private static func scaledSize(width: Int, height: Int, maxEdge: Int) -> (Int, Int) {
        let w = max(width, 2)
        let h = max(height, 2)
        let longest = max(w, h)
        guard longest > maxEdge else { return (even(w), even(h)) }
        let scale = Double(maxEdge) / Double(longest)
        return (even(Int((Double(w) * scale).rounded())), even(Int((Double(h) * scale).rounded())))
    }

    private static func even(_ value: Int) -> Int {
        value % 2 == 0 ? value : value - 1
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
