@preconcurrency import AVFoundation
@preconcurrency import LiveKitWebRTC

final class VideoOutput: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    let layer: AVSampleBufferDisplayLayer
    private let renderer: AVSampleBufferVideoRenderer

    @MainActor override init() {
        let display = AVSampleBufferDisplayLayer()
        layer = display
        renderer = display.sampleBufferRenderer
        super.init()
    }

    func setSize(_: CGSize) {}

    /// AVSampleBufferVideoRenderer accepts samples on the decoder queue.
    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let image = (frame?.buffer as? LKRTCCVPixelBuffer)?.pixelBuffer else { return }
        if renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        guard renderer.isReadyForMoreMediaData else { return }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                           formatDescriptionOut: &format) == noErr, let format else { return }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateForImageBuffer(allocator: nil, imageBuffer: image, dataReady: true,
                                                 makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sample)
    }

    @MainActor
    static func pattern(_ source: LKRTCVideoSource) async throws {
        let capturer = LKRTCVideoCapturer(delegate: source)
        var pixels: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels) == kCVReturnSuccess,
            let pixels, CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else { throw Failure("pixels") }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)
        let y = CVPixelBufferGetBaseAddressOfPlane(pixels, 0)!
        let uv = CVPixelBufferGetBaseAddressOfPlane(pixels, 1)!.assumingMemoryBound(to: UInt8.self)
        let bars: [(Int32, UInt8, UInt8)] = [(200, 128, 128), (188, 48, 140), (158, 160, 46), (128, 65, 55), (100, 191, 201), (75, 96, 210), (50, 208, 116), (20, 128, 128)]
        for (i, bar) in bars.enumerated() {
            for row in 0 ..< 1080 {
                memset(y.advanced(by: row * stride + i * 240), bar.0, 240)
            }
            for row in 0 ..< 540 {
                for col in 0 ..< 120 {
                    let offset = row * uvStride + i * 240 + col * 2
                    uv[offset] = bar.1
                    uv[offset + 1] = bar.2
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let buffer = LKRTCCVPixelBuffer(pixelBuffer: pixels)
        for _ in 0 ..< 180 {
            source.capturer(capturer, didCapture: LKRTCVideoFrame(buffer: buffer, rotation: ._0,
                                                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds)))
            try await Task.sleep(for: .milliseconds(33))
        }
    }
}
