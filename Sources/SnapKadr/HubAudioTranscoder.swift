import AVFoundation
import Foundation

/// Перекодирует длинную аудиодорожку записи в компактный AAC mono для загрузки в Hub.
/// Оригинал не меняется; результат — временный `.m4a`, его удаляет вызывающий код.
enum HubAudioTranscoder {
    enum Failure: LocalizedError {
        case noAudioTrack
        case readerFailed(String)
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "в файле нет аудиодорожки"
            case .readerFailed(let msg): return "чтение аудио: \(msg)"
            case .writerFailed(let msg): return "запись аудио: \(msg)"
            }
        }
    }

    static func compact(_ source: URL, bitrate: Int = 64_000, sampleRate: Double = 44_100) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure.noAudioTrack
        }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("hub-compact-\(UUID().uuidString).m4a")

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
        ])
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            throw Failure.readerFailed("reader rejects output")
        }
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
            AVEncoderBitRateKey: bitrate,
        ])
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else {
            throw Failure.writerFailed("writer rejects input")
        }
        writer.add(writerInput)

        guard reader.startReading() else {
            throw Failure.readerFailed(reader.error?.localizedDescription ?? "startReading")
        }
        guard writer.startWriting() else {
            throw Failure.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let queue = DispatchQueue(label: "com.snapkadr.hub.transcode")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerInput.requestMediaDataWhenReady(on: queue) {
                while writerInput.isReadyForMoreMediaData {
                    if let sample = readerOutput.copyNextSampleBuffer() {
                        writerInput.append(sample)
                    } else {
                        writerInput.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }

        if reader.status == .failed {
            try? FileManager.default.removeItem(at: output)
            throw Failure.readerFailed(reader.error?.localizedDescription ?? "unknown")
        }

        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw Failure.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
        return output
    }
}
