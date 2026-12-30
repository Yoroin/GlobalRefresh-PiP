import Foundation
import CoreGraphics

@main
struct ClockStyleTests {
    static func main() {
        let compact = CGSize(width: 200, height: 22)
        let standard = CGSize(width: 100, height: 44)
        let roomy = CGSize(width: 200, height: 72)
        precondition(ClockWindowPreset.allCases.map { $0.size } == [compact, standard, roomy])
        precondition(ClockWindowPreset.size(for: .nan) == standard)
        for step in 1...2200 {
            let h = CGFloat(step) / 10
            var draft = ClockSizeDraft(height: h)
            precondition(draft.size == CGSize(width: step == 1 ? 300 : (step == 440 ? 100 : 200), height: h))
            for p in ClockWindowPreset.allCases {
                precondition(draft.select(p) == p.size)
                precondition(draft.takeSize() == nil)
            }
        }
        var live = ClockSizeDraft(height: 44)
        precondition(live.update(height: 44, editing: true) == nil)
        precondition(live.takeSize() == nil)
        for i in 1...36 {
            let h = CGFloat(i)
            let size = live.update(height: h, editing: true)
            precondition(size == CGSize(width: 200, height: h))
            precondition(live.update(height: h, editing: true) == nil)
            precondition(live.pending == nil)
        }
        live.update(height: 173.32, editing: false)
        precondition(live.takeSize() == CGSize(width: 200, height: 173.3))
        precondition(live.takeSize() == nil)
        precondition(live.update(height: 44, editing: true) == standard)
        precondition(live.takeSize() == standard)
        precondition(live.update(height: 0.1, editing: true) == CGSize(width: 300, height: 0.1))
        precondition(live.select(.standard) == standard && live.takeSize() == nil)
        let screen = CGSize(width: 834, height: 1210)
        var ref = ClockSizeReference(display: screen)
        let actual = CGSize(width: 309, height: 136)
        precondition(ref.record(actual, for: standard, opening: true))
        precondition(!ref.record(actual, for: compact, opening: true))
        precondition(ref.record(CGSize(width: 378, height: 136), for: roomy, opening: true))
        precondition(!ref.isEnlarged(actual, standard: standard, display: screen))
        let zoomed = CGSize(width: 400, height: 176)
        precondition(ref.isEnlarged(zoomed, standard: standard, display: screen))
        precondition(!ref.isEnlarged(zoomed, standard: standard, display: CGSize(width: 1210, height: 834)))
        let preview = CGSize(width: 320, height: 128)
        for live in [CGSize(width: 189, height: 100.333), CGSize(width: 218.333, height: 96)] {
            let h: CGFloat = live.width == 189 ? 53 : 44
            let layout = ClockStyle.previewLayout(width: 100, height: h, live: live, available: preview)
            precondition(layout.size.width == live.width && layout.size.height == live.height && layout.factor == 1)
        }
        for w in [CGFloat(80), 100, 180, 300] {
            for h in [CGFloat(12), 22, 44, 72, 220] {
                let layout = ClockStyle.previewLayout(width: w, height: h, live: nil, available: preview)
                precondition(layout.factor > 0 && layout.factor <= 1)
                precondition(layout.size.width <= 300.01 && layout.size.height <= 116.01)
                precondition(abs(layout.size.width / layout.size.height - w / h) < 0.001)
            }
        }
        var original = ClockStyle()
        let quiet = original.displayed(saver: true)
        precondition(!quiet.clock && !quiet.seconds && !quiet.milliseconds)
        precondition(!quiet.speed)
        precondition(!original.showsTraffic(height: 72, saver: true))
        precondition(!original.showsFractions(saver: true))
        precondition(original.displayed(saver: false) == ClockStyle())
        precondition(original.showsTraffic(height: 32, saver: false))
        precondition(!original.showsTraffic(height: 31, saver: false))
        original.clock = false
        let hidden = original.displayed(saver: false)
        precondition(!hidden.seconds && !hidden.milliseconds && hidden.speed)
        precondition(quiet.labelSize(height: 67.8, trafficVisible: false) == 34)
        precondition(quiet.labelSize(height: 44, trafficVisible: false) == 44 * 0.60)
        precondition(hidden.labelSize(height: 44, trafficVisible: true) == 44 * 0.39)
        precondition(ClockStyle().labelSize(height: 44, trafficVisible: false) == 44 * 0.46)
        var rateOnly = original
        rateOnly.speed = false
        precondition(rateOnly.labelSize(height: 44, trafficVisible: false) == quiet.labelSize(height: 44, trafficVisible: false))
        var tier = ClockTier(maximum: 120)
        tier.observe(timestamp: 0, target: 1.0 / 120)
        precondition(tier.current == 120)
        tier.reset()
        tier.observe(timestamp: 0, target: 1.0 / 80)
        tier.observe(timestamp: 0.0125, target: 0.0125 + 1.0 / 120)
        precondition(tier.current == 80 && tier.peak == 120)
        tier.observe(timestamp: 0.021, target: 0.021 + 1.0 / 80)
        tier.clearPeak()
        precondition(tier.current == 80 && tier.peak == 0)
        for frame in 0..<3 {
            let t = 0.0335 + Double(frame) / 120
            tier.observe(timestamp: t, target: t + 1.0 / 120)
            precondition(tier.current == (frame == 2 ? 120 : 80))
        }
        for frame in 0..<11 {
            let t = 0.06 + Double(frame) / 80
            tier.observe(timestamp: t, target: t + 1.0 / 80)
        }
        precondition(tier.current == 80 && tier.peak == 120)
        var detector = ClockTier(maximum: 120)
        var stamp = 0.0
        func send(_ hz: Int) {
            let end = stamp + 1.0 / Double(hz)
            detector.observe(timestamp: stamp, target: end, backgroundDetection: true)
            stamp = end
        }
        send(120)
        precondition(detector.current == nil)
        send(80)
        for _ in 0..<10 {
            for _ in 0..<4 { send(120) }
            for _ in 0..<3 { send(80) }
            precondition(detector.current == 80)
        }
        for _ in 0..<12 { send(80) }
        for _ in 0..<9 { send(120) }
        precondition(detector.current == 80)
        stamp += 0.2
        send(120)
        precondition(detector.current == 80)
        for _ in 0..<35 { send(120) }
        precondition(detector.current == 80)
        for _ in 0..<2 { send(120) }
        precondition(detector.current == 120)
        for _ in 0..<8 { send(80) }
        precondition(detector.current == 80)
        detector.reset()
        for _ in 0..<7 {
            for _ in 0..<5 { send(120) }
            send(60)
        }
        precondition(detector.current == 120)
        for _ in 0..<10 { send(60) }
        precondition(detector.current == 60)
        // 120 targets can arrive on a 60 Hz observer. A short flick is not a tier change.
        func sample60(_ hz: Int) {
            detector.observe(timestamp: stamp, target: stamp + 1.0 / Double(hz), backgroundDetection: true)
            stamp += 1.0 / 60
        }
        for _ in 0..<4 { sample60(80) }
        precondition(detector.current == 80)
        for _ in 0..<4 {
            for _ in 0..<13 {
                sample60(120)
                precondition(detector.current == 80)
            }
            for _ in 0..<8 { sample60(80) }
        }
        for _ in 0..<17 { sample60(120) }
        stamp += 0.2
        for _ in 0..<18 { sample60(120) }
        precondition(detector.current == 80)
        for _ in 0..<2 { sample60(120) }
        precondition(detector.current == 120)
        // A 60 Hz observer may alternate 120 and 60 targets during page swipes.
        detector.reset()
        for _ in 0..<24 { sample60(60) }
        for _ in 0..<10 {
            for hz in [120, 60, 120, 60, 60] { sample60(hz) }
            precondition(detector.current == 60)
        }
        for _ in 0..<12 { sample60(60) }
        for _ in 0..<3 { sample60(120) }
        precondition(detector.current == 60)
        sample60(120)
        precondition(detector.current == 120 && detector.fastRises == 1)
        sample60(60)
        precondition(detector.current == 120)
        for _ in 0..<5 { sample60(60) }
        precondition(detector.current == 60)
        for _ in 0..<8 {
            for hz in [120, 60, 120, 80, 120] { sample60(hz) }
            precondition(detector.current != 120)
        }
        for _ in 0..<24 { sample60(60) }
        for i in 0..<50 {
            sample60([120, 60, 120, 60, 120][i % 5])
            if i < 5 { precondition(detector.current == 60) }
            if i >= 5 { precondition(detector.current == 120) }
        }
        detector.clearPeak()
        precondition(detector.fastRises == 0 && detector.current == 120)
        for _ in 0..<6 { sample60(60) }
        precondition(detector.current == 60)
        for _ in 0..<3 {
            for _ in 0..<3 { sample60(120) }
            stamp += 0.2
            precondition(detector.current == 60)
        }
        detector.reset()
        for _ in 0..<4 { sample60(120) }
        precondition(detector.current == 120)
        for _ in 0..<10 { sample60(80) }
        precondition(detector.current == 80)
        for _ in 0..<10 { sample60(120) }
        precondition(detector.current == 80)
        // One low sample at the end of a swipe must not take over the label.
        detector.reset()
        for _ in 0..<4 { sample60(120) }
        sample60(48)
        precondition(detector.current == 120)
        for _ in 0..<6 { sample60(60) }
        precondition(detector.current == 60)
        for _ in 0..<8 { send(48) }
        precondition(detector.current == 60)
        send(120)
        for _ in 0..<8 { send(48) }
        precondition(detector.current == 60)
        for _ in 0..<4 { send(48) }
        precondition(detector.current == 48)
        for _ in 0..<4 { sample60(120) }
        precondition(detector.current == 120)
        for _ in 0..<12 { send(45) }
        precondition(detector.current == 45)
        var idle = DetectionWindow()
        for i in 0..<288 {
            let t = Double(i) / 48
            idle.sample(timestamp: t, target: t + 1.0 / 48)
        }
        precondition(idle.targets48 == 288 && idle.delivered48 == 287)
        var gaps = DetectionWindow()
        for i in 0..<60 {
            let t = Double(i) / 60
            gaps.sample(timestamp: t, target: t + 1.0 / 120)
        }
        precondition(gaps.delivered60 == 59 && gaps.delivered120 == 0)
        precondition(abs(gaps.seconds120 - 0.5) < 0.001)
        var window = DetectionWindow()
        var time = 0.0
        for rate in [80, 120, 60, 120] {
            for _ in 0..<rate {
                let next = time + 1.0 / Double(rate)
                window.sample(timestamp: time, target: next)
                time = next
            }
        }
        precondition(abs(window.seconds120 - 2) < 0.001 && abs(window.longest120 - 1) < 0.001)
        precondition(abs(window.seconds80 - 1) < 0.001 && abs(window.seconds60 - 1) < 0.001)
        window.sample(timestamp: time + 0.1, target: time + 0.1 + 1.0 / 120)
        precondition(abs(window.longest120 - 1) < 0.001)
        precondition(window.callbacks == 381)
        var traffic = ClockTraffic()
        precondition(traffic.sample(["en0": .init(up: 10, down: 20)], at: 0) == nil)
        let rate = traffic.sample(["en0": .init(up: 110, down: 220)], at: 1)
        precondition(rate?.up == 100 && rate?.down == 200)
        precondition(traffic.sample(["en0": .init(up: 210, down: 420)], at: 5) == nil)
    }
}
