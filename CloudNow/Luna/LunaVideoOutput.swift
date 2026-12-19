@preconcurrency import AVFoundation
@preconcurrency import LiveKitWebRTC
import os

final class LunaVideoOutput: NSObject, LKRTCVideoRenderer, @unchecked Sendable {
    let layer: AVSampleBufferDisplayLayer
    private nonisolated(unsafe) let renderer: AVSampleBufferVideoRenderer
    private let i420Converter = I420FrameConverter()
    private let frameState = OSAllocatedUnfairLock(initialState: false)
    private let firstFrameHandler = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    @MainActor override init() {
        let display = AVSampleBufferDisplayLayer()
        layer = display
        renderer = display.sampleBufferRenderer
        super.init()
    }

    func setFirstFrameHandler(_ handler: (@Sendable () -> Void)?) {
        firstFrameHandler.withLock { $0 = handler }
    }

    func resetFrameTracking() {
        frameState.withLock { $0 = false }
    }

    nonisolated func setSize(_: CGSize) {}

    /// AVSampleBufferVideoRenderer accepts samples on the decoder queue.
    nonisolated func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let buffer = frame?.buffer else { return }
        let image: CVPixelBuffer
        if let hwBuffer = buffer as? LKRTCCVPixelBuffer {
            image = hwBuffer.pixelBuffer
        } else if let i420 = buffer as? LKRTCI420Buffer,
                  let converted = i420Converter.convert(i420)
        {
            image = converted
        } else {
            return
        }
        if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
            renderer.flush()
        }
        guard renderer.isReadyForMoreMediaData else { return }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil,
            imageBuffer: image,
            formatDescriptionOut: &format
        ) == noErr, let format else { return }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreateForImageBuffer(
            allocator: nil,
            imageBuffer: image,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sample)
        let isFirstFrame = frameState.withLock { delivered -> Bool in
            guard !delivered else { return false }
            delivered = true
            return true
        }
        if isFirstFrame {
            let handler = firstFrameHandler.withLock { $0 }
            handler?()
        }
    }
}
