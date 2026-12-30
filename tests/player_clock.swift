import AVFoundation
import UIKit

// Standalone simulator target. The renderer, backing movie and display policies come from the app.
enum AppDebugLogger { static func logRuntime(_ text: String) {} }
enum L10n { static func text(_ zh: String, _ en: String) -> String { zh } }

@main
struct PlayerClockTests {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let feed = PlayerClockFeed()
        var style = ClockStyle()
        let stamp = Date(timeIntervalSince1970: 100)
        feed.configure(style: style, height: 22, visible: true)
        precondition(feed.frame(at: stamp, uptime: 1).hz == nil)
        feed.publish(hz: 80, traffic: nil, timestamp: 1)
        let frame = feed.frame(at: stamp, uptime: 1.1)
        precondition(frame.hz == 80 && frame.traffic == nil)
        precondition(feed.frame(at: stamp.addingTimeInterval(0.05), uptime: 1.2) == frame)
        precondition(feed.frame(at: stamp.addingTimeInterval(0.11), uptime: 1.2) != frame)
        precondition(feed.frame(at: stamp, uptime: 2).hz == nil)
        feed.configure(style: style, height: 44, visible: true)
        feed.publish(hz: 60, traffic: "up/down", timestamp: 2)
        precondition(feed.frame(at: stamp, uptime: 2.1).traffic == "up/down")
        precondition(feed.frame(at: stamp, uptime: 3.5).traffic == ClockTraffic.waiting)
        feed.configure(style: style, height: 44, visible: false)
        let paused = feed.frame(at: stamp, uptime: 2.2)
        precondition(paused.hz == nil && paused.traffic == nil && !paused.visible)
        feed.configure(style: style, height: 44, visible: true)
        precondition(feed.frame(at: stamp, uptime: 2.3).hz == nil)
        feed.configure(style: style, height: 1, visible: true)
        feed.publish(hz: 120, traffic: nil, timestamp: 3)
        precondition(!feed.frame(at: stamp, uptime: 3.1).visible)
        feed.configure(style: style.displayed(saver: true), height: 44, visible: true)
        let saved = feed.frame(at: stamp, uptime: 3.2)
        precondition(saved.tick == 0 && saved.traffic == nil && !saved.style.clock)
        print("PASS: no reading, stale sample, fraction cadence, network, pause, resume, 1 pt, saver")

        func render(_ name: String, height: Int, hz: Int?, style: ClockStyle, active: Bool = true) throws -> Data {
            let size = CGSize(width: 900, height: (height * 3 + 1) / 2 * 2)
            let file = output.appendingPathComponent("source-\(height).mov")
            try PlaceholderVideoFactory.prepare(at: file, size: size, text: "Floating window running",
                                                longVideo: true, cancelled: { false })
            let asset = AVURLAsset(url: file)
            let clock = PlayerClockFeed()
            clock.configure(style: style, height: CGFloat(height), visible: active)
            let composition = ReferenceStyleTimeVideoComposition.make(asset: asset, renderSize: size, clock: clock)!
            let reader = AVAssetImageGenerator(asset: asset)
            reader.videoComposition = composition
            reader.requestedTimeToleranceBefore = .zero
            reader.requestedTimeToleranceAfter = .zero
            clock.publish(hz: hz, traffic: "↑ 1.2 KB/s     ↓ 12.6 MB/s", timestamp: CACurrentMediaTime())
            let image = try reader.copyCGImage(at: CMTime(value: 9, timescale: 30), actualTime: nil)
            precondition(image.width == Int(size.width) && image.height == Int(size.height))
            let png = UIImage(cgImage: image).pngData()!
            try png.write(to: output.appendingPathComponent(name + ".png"))
            return png
        }

        let light = try render("Light22", height: 22, hz: 80, style: style)
        style.dark = true
        let dark = try render("Dark44", height: 44, hz: 120, style: style)
        let noSample = try render("NoSample", height: 22, hz: nil, style: style)
        let saver = try render("Saver22", height: 22, hz: 60, style: style.displayed(saver: true))
        let stopped = try render("Suspended", height: 22, hz: 60, style: style, active: false)
        let minimum = try render("Minimum", height: 1, hz: nil, style: style)
        let tall = try render("Tall220", height: 220, hz: 120, style: style)
        precondition(Set([light, dark, noSample, saver, stopped, minimum, tall]).count == 7)
        precondition(saver.count > stopped.count && noSample.count > stopped.count)
        print("PASS: AVAssetImageGenerator decoded actual PlayerLayer composition for 7 states (fixture readings)")
        try playback(source: output.appendingPathComponent("source-22.mov"), output: output)
    }

    private static func playback(source: URL, output: URL) throws {
        let item = AVPlayerItem(url: source)
        let clock = PlayerClockFeed()
        let style = ClockStyle()
        clock.configure(style: style, height: 22, visible: true)
        item.videoComposition = ReferenceStyleTimeVideoComposition.make(
            asset: item.asset, renderSize: CGSize(width: 900, height: 66), clock: clock
        )!
        let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(video)
        let player = AVPlayer(playerItem: item)
        let layer = AVPlayerLayer(player: player)
        layer.frame = CGRect(x: 0, y: 0, width: 300, height: 22)
        player.isMuted = true
        player.actionAtItemEnd = .none
        let loop = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                           queue: .main) { _ in
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
        defer {
            NotificationCenter.default.removeObserver(loop)
            player.pause()
            layer.player = nil
        }
        var reads = 0, changes = 0
        var previous = 0, lastTime = 0.0
        var looped = false
        var captures = Set<String>()
        player.play()
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 23 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.045))
            let time = player.currentTime()
            let sec = time.seconds
            if item.status == .failed { throw item.error! }
            guard sec.isFinite else { continue }
            if lastTime > 13 && sec < 2 { looped = true }
            lastTime = sec
            let visible = looped || sec < 6 || sec > 9
            clock.configure(style: style, height: 22, visible: visible)
            if sec < 3 || sec > 9 {
                clock.publish(hz: looped ? 90 : (sec < 3 ? 80 : 120), traffic: nil, timestamp: CACurrentMediaTime())
            }
            guard video.hasNewPixelBuffer(forItemTime: time),
                  let pixel = video.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { continue }
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            let bytes = CVPixelBufferGetBaseAddress(pixel)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixel)
            var darkPixels = 0
            for y in 0..<CVPixelBufferGetHeight(pixel) {
                for x in 0..<CVPixelBufferGetWidth(pixel) where bytes[y * stride + x * 4] < 100 { darkPixels += 1 }
            }
            CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
            if darkPixels != previous { changes += 1 }
            reads += 1
            previous = darkPixels
            let name: String?
            switch (looped, sec) {
            case (false, 1.5..<2.9): name = "Before"
            case (false, 5..<5.9): name = "Expired"
            case (false, 8..<8.9): name = "Paused"
            case (false, 12..<14): name = "Resumed"
            case (true, 1.5..<2.8): name = "Looped"
            default: name = nil
            }
            if let name, captures.insert(name).inserted {
                let ci = CIImage(cvPixelBuffer: pixel)
                let image = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(ci, from: ci.extent)!
                try UIImage(cgImage: image).pngData()!.write(to: output.appendingPathComponent(name + ".png"))
                print("Playback \(name): \(sec)s, \(darkPixels) ink pixels")
                precondition(name == "Paused" ? darkPixels == 0 : darkPixels > 80)
                if name == "Looped" { break }
            }
        }
        print("AVPlayer: \(reads) reads, \(changes) changes, loop=\(looped), captures=\(captures.sorted())")
        precondition(looped && changes > 30 && captures.count == 5)
    }
}
