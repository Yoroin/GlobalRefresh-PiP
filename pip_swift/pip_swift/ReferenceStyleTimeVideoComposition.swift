//
//  ReferenceStyleTimeVideoComposition.swift
//  pip_swift
//

import AVFoundation
import CoreVideo
import Foundation
import UIKit

// Each player item owns its feed. The compositor never calls into the view controller.
final class PlayerClockFeed {
    struct Frame: Equatable {
        var style = ClockStyle()
        var height: CGFloat = 0
        var visible = false
        var hz: Int?
        var traffic: String?
        var tick = 0
    }

    private let lock = NSLock()
    private var value = Frame()
    private var sampledAt = -Double.infinity

    func configure(style: ClockStyle, height: CGFloat, visible: Bool) {
        lock.lock()
        defer { lock.unlock() }
        value.style = style
        value.height = height
        value.visible = visible && height >= 12
        if !value.visible { value.hz = nil; sampledAt = -.infinity }
        if !value.visible || !style.showsTraffic(height: height, saver: false) { value.traffic = nil }
    }

    func publish(hz: Int?, traffic: String?, timestamp: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard value.visible else { return }
        value.hz = hz
        value.traffic = traffic
        sampledAt = timestamp
    }

    func frame(at date: Date, uptime: Double) -> Frame {
        lock.lock()
        var result = value
        let age = uptime - sampledAt
        lock.unlock()
        if age < 0 || age >= 1 { result.hz = nil }
        if result.style.showsTraffic(height: result.height, saver: false), result.visible {
            if age < 0 || age >= 1.5 || result.traffic == nil { result.traffic = ClockTraffic.waiting }
        } else {
            result.traffic = nil
        }
        // The backing movie loops; use wall time, never the movie's presentation timestamp.
        if result.visible && result.style.clock {
            let resolution = result.style.milliseconds ? 10.0 : (result.style.seconds ? 1.0 : 1.0 / 60)
            result.tick = Int(date.timeIntervalSince1970 * resolution)
        }
        return result
    }
}

final class ReferenceStyleTimeVideoComposition: NSObject, AVVideoCompositing {
    static func make(
        asset: AVAsset,
        renderSize: CGSize,
        duration: CMTime? = nil,
        clock: PlayerClockFeed? = nil
    ) -> AVVideoComposition? {
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        let instruction = ReferenceStyleTimeVideoCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration ?? asset.duration),
            sourceTrackID: track.trackID, clock: clock
        )
        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = ReferenceStyleTimeVideoComposition.self
        composition.instructions = [instruction]
        composition.renderSize = renderSize
        let targetFPS = clock == nil ? max(60, UIScreen.main.maximumFramesPerSecond) : 30
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        return composition
    }

    private let renderQueue = DispatchQueue(label: "pip.referenceStyleTimeVideoComposition")
    private var previous: (PlayerClockFeed.Frame, CVPixelBuffer)?
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()

    let sourcePixelBufferAttributes: [String: Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_32BGRA,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ]

    var supportsWideColorSourceFrames: Bool { false }
    var supportsHDRSourceFrames: Bool { false }
    var supportsSourceTaggedBuffers: Bool { false }
    var canConformColorOfSourceFrames: Bool { false }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderQueue.async { self.previous = nil }
    }

    func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        renderQueue.async { [weak self] in
            guard let self else {
                asyncVideoCompositionRequest.finishCancelledRequest()
                return
            }

            let renderContext = asyncVideoCompositionRequest.renderContext
            let now = Date()
            let instruction = asyncVideoCompositionRequest.videoCompositionInstruction as? ReferenceStyleTimeVideoCompositionInstruction
            let frame = instruction?.clock?.frame(at: now, uptime: CACurrentMediaTime())
            if let frame, let (key, cached) = self.previous, key == frame,
               CVPixelBufferGetWidth(cached) == Int(renderContext.size.width),
               CVPixelBufferGetHeight(cached) == Int(renderContext.size.height) {
                asyncVideoCompositionRequest.finish(withComposedVideoFrame: cached)
                return
            }
            guard let outputBuffer = renderContext.newPixelBuffer() else {
                asyncVideoCompositionRequest.finish(with: NSError(domain: "ReferenceStyleTimeVideoComposition", code: 1))
                return
            }

            if !self.drawReferenceFrame(into: outputBuffer, renderSize: renderContext.size,
                                        compositionTime: asyncVideoCompositionRequest.compositionTime,
                                        frame: frame, date: now) {
                asyncVideoCompositionRequest.finish(with: NSError(domain: "ReferenceStyleTimeVideoComposition", code: 2))
                return
            }
            self.previous = frame.map { ($0, outputBuffer) }
            asyncVideoCompositionRequest.finish(withComposedVideoFrame: outputBuffer)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        renderQueue.async { }
    }

    private func drawReferenceFrame(into pixelBuffer: CVPixelBuffer, renderSize: CGSize, compositionTime: CMTime,
                                    frame: PlayerClockFeed.Frame?, date: Date) -> Bool {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return false
        }

        let bounds = CGRect(x: 0, y: 0, width: max(renderSize.width, 1), height: max(renderSize.height, 1))
        context.setFillColor(UIColor(white: frame?.style.dark == true ? 0.11 : 1, alpha: 1).cgColor)
        context.fill(bounds)
        if let frame, !frame.visible { return true }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer {
            UIGraphicsPopContext()
            context.restoreGState()
        }
        if let frame {
            drawClock(frame, at: date, in: bounds, context: context)
            return true
        }

        let frameIndex = Int64(CMTimeGetSeconds(compositionTime) * 120)
        let whiteLevel: CGFloat = frameIndex.isMultiple(of: 2) ? 0.992 : 0.984
        context.setFillColor(UIColor(white: whiteLevel, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: min(bounds.width, 2), height: min(bounds.height, 2)))
        return true
    }

    private func drawClock(_ frame: PlayerClockFeed.Frame, at date: Date, in bounds: CGRect, context: CGContext) {
        let scale = bounds.height / frame.height
        let style = frame.style
        let format = style.format(saver: false)
        if formatter.dateFormat != format { formatter.dateFormat = format }
        let size = style.labelSize(height: frame.height, trafficVisible: frame.traffic != nil) * scale
        let title = NSMutableAttributedString(attributedString: style.labelText(hz: frame.hz, date: date, formatter: formatter, size: size))
        let ink: UIColor = style.dark ? .white : .black
        title.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: title.length))

        func centered(_ text: NSAttributedString, y: CGFloat, maxHeight: CGFloat) {
            let extent = text.size()
            let fit = min(1, bounds.width * 0.94 / max(1, extent.width), maxHeight / max(1, extent.height))
            context.saveGState()
            context.translateBy(x: bounds.midX, y: y)
            context.scaleBy(x: fit, y: fit)
            text.draw(at: CGPoint(x: -extent.width / 2, y: -extent.height / 2))
            context.restoreGState()
        }
        if let traffic = frame.traffic {
            centered(title, y: bounds.height * 0.30, maxHeight: bounds.height * 0.54)
            let line = NSAttributedString(string: traffic, attributes: [
                .foregroundColor: ink.withAlphaComponent(0.8),
                .font: UIFont.monospacedDigitSystemFont(ofSize: min(15, frame.height * 0.27) * scale, weight: .medium)
            ])
            centered(line, y: bounds.height * 0.77, maxHeight: bounds.height * 0.38)
        } else {
            centered(title, y: bounds.midY, maxHeight: bounds.height * 0.88)
        }
    }
}

final class ReferenceStyleTimeVideoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let clock: PlayerClockFeed?
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    var containsTweening: Bool { clock != nil }
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let requiredSourceSampleDataTrackIDs: [NSValue]? = nil

    init(timeRange: CMTimeRange, sourceTrackID: CMPersistentTrackID, clock: PlayerClockFeed? = nil) {
        self.clock = clock
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = [NSNumber(value: sourceTrackID)]
        super.init()
    }
}
