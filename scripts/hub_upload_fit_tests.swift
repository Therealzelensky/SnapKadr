// swiftc -parse-as-library -framework AVFoundation \
//   Sources/SnapKadr/HubUploadFit.swift Sources/SnapKadr/HubMediaShrinker.swift \
//   Sources/SnapKadr/HubAudioTranscoder.swift scripts/hub_upload_fit_tests.swift \
//   -o /tmp/hub_upload_fit_tests && /tmp/hub_upload_fit_tests
import AVFoundation
import Foundation

private var failures = 0
private func expect(_ c: @autoclosure () -> Bool, _ m: String) {
    if c() { print("PASS  \(m)") } else { failures += 1; print("FAIL  \(m)") }
}

@main
enum HubUploadFitTests {
    static func main() async {
        let maxBytes = HubUploadFit.maxHubFileBytes
        expect(
            HubUploadFit.plan(byteCount: 898_783_353, mime: "video/mp4", maxBytes: maxBytes) == .shrink,
            "screen mp4 over 512MB is shrunk"
        )
        expect(
            HubUploadFit.plan(byteCount: 642_232_868, mime: "audio/mp4", maxBytes: maxBytes) == .shrink,
            "mic m4a over 512MB is shrunk"
        )
        expect(
            HubUploadFit.plan(byteCount: 41_806_503, mime: "audio/mp4", maxBytes: maxBytes) == .uploadAsIs,
            "system audio under the limit stays as-is"
        )
        expect(
            HubUploadFit.plan(byteCount: 999_999_999, mime: "application/json", maxBytes: maxBytes) == .reject,
            "non-media over the limit is rejected"
        )

        do {
            let source = try await writeClip()
            defer { try? FileManager.default.removeItem(at: source) }
            let fitted = try await HubMediaShrinker.fit(source, maxBytes: 80_000)
            defer { try? FileManager.default.removeItem(at: fitted.url) }
            let size = (try? fitted.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
            expect(fitted.mime == "video/mp4", "shrunk screen stays video")
            expect(size <= 80_000, "shrunk screen is under the limit (\(size))")
            let duration = try await AVURLAsset(url: fitted.url).load(.duration).seconds
            expect(duration > 1.5, "shrink keeps the clip, duration \(duration)")
        } catch {
            failures += 1
            print("FAIL  shrink clip: \(error)")
        }

        if failures == 0 {
            print("OK")
        } else {
            fputs("\(failures) failed\n", stderr)
            exit(1)
        }
    }

    /// Short high-bitrate clip so a tight byte limit has to re-encode, not pass the file through.
    private static func writeClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hub-fit-src-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 640,
            AVVideoHeightKey: 360,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 8_000_000,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw ShrinkTestError.writer }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 640,
                kCVPixelBufferHeightKey as String: 360,
            ]
        )
        guard writer.startWriting() else { throw ShrinkTestError.writer }
        writer.startSession(atSourceTime: .zero)
        let fps: Int32 = 15
        let frames = 30
        for index in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                640,
                360,
                kCVPixelFormatType_32BGRA,
                nil,
                &buffer
            )
            guard let buffer else { throw ShrinkTestError.writer }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, index % 2 == 0 ? 0x20 : 0xE0, CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(index), timescale: fps)
            guard adaptor.append(buffer, withPresentationTime: time) else { throw ShrinkTestError.writer }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw ShrinkTestError.writer }
        return url
    }
}

private enum ShrinkTestError: Error {
    case writer
}
