import SwiftUI
import UIKit

// Estimate the system-scheduled callback tier, not another app's rendered FPS.
struct ClockTier {
    private static let modes = [30, 45, 60, 75, 80, 90, 100, 120]
    private static let detectionModes = modes + [40, 48]
    private let maximum: Int
    private var candidate = 0
    private var count = 0
    private var since = 0.0
    private var highSamples: UInt16 = 0
    private var otherSamples: UInt16 = 0
    private(set) var fastRises = 0
    private var highSince: Double?
    private var highCount = 0
    private var sampleCount = 0
    private var previousSample: Double?
    private(set) var current: Int?
    private(set) var peak = 0

    mutating func clearPeak() {
        peak = 0
        fastRises = 0
    }

    init(maximum: Int) { self.maximum = maximum }

    mutating func reset() { self = Self(maximum: maximum) }

    mutating func observe(timestamp: Double, target: Double, backgroundDetection: Bool = false) {
        if backgroundDetection {
            if let previousSample, timestamp - previousSample > 0.05 || timestamp <= previousSample {
                highSamples = 0
                otherSamples = 0
                highSince = nil
                count = 0
            }
            previousSample = timestamp
        }
        let interval = target - timestamp
        guard interval > 0.001, interval <= 1 else {
            highSamples = 0
            otherSamples = 0
            highSince = nil
            count = 0
            return
        }
        let raw = Int((1 / interval).rounded())
        peak = max(peak, raw)
        let modes = backgroundDetection ? Self.detectionModes : Self.modes
        let nearest = modes.min { abs($0 - raw) < abs($1 - raw) } ?? raw
        let normalized = raw < 30 ? raw : (abs(nearest - raw) <= 5 ? nearest : Int((Double(raw) / 5).rounded()) * 5)
        let next = min(maximum, normalized)
        if backgroundDetection {
            // Count target tiers, but measure their persistence using callback timestamps.
            highSamples = ((highSamples << 1) | (next == 120 ? 1 : 0)) & 0x0fff
            otherSamples = ((otherSamples << 1) | (next <= 60 || next == 120 ? 0 : 1)) & 0x0fff
            let votes = highSamples.nonzeroBitCount
            let recent = (highSamples & 0x3f).nonzeroBitCount
            // Sub-60 readings during deceleration must pass the normal candidate
            // filter, even when dropping from 120. A high target breaks the streak.
            if next >= 60 && candidate < 60 { count = 0 }
            if current == 120 && next >= 60 {
                // Don't immediately undo a short-window rise on the first 60 target.
                let settled = recent == 0 || (votes <= 4 && recent <= 2)
                if next != 120 && (next == 60 ? settled : votes <= 5) {
                    current = next
                    count = 0
                }
                return
            }

            if next == 120 && highSince == nil {
                highSince = timestamp
                highCount = 0
                sampleCount = 0
            }
            if highSince != nil {
                sampleCount += 1
                if next == 120 { highCount += 1 }
                if sampleCount >= 10 && highCount * 5 < sampleCount * 4 {
                    highSince = nil
                }
            }
            if next == 120 {
                let strict = votes >= 10 && timestamp - (highSince ?? timestamp) >= 0.3
                // A stream without intermediate tiers can reveal a swipe in a few callbacks.
                // Recent intermediate tiers still require sustained evidence.
                let fast = (current ?? 0) <= 60 && otherSamples == 0
                    && (recent >= 4 || (highSamples & 0x1ff).nonzeroBitCount >= 5)
                if strict || fast {
                    if fast { fastRises += 1 }
                    current = 120
                    highSince = nil
                    count = 0
                }
                return
            }
        }
        guard let old = current, old != next else {
            current = next
            count = 0
            return
        }
        if candidate != next || count == 0 {
            candidate = next
            count = 0
            since = timestamp
        }
        count += 1
        let rising = next > old
        let delay = backgroundDetection && old >= 60 && next < 60 ? 0.20 : 0.10
        if count >= (rising ? 3 : 4), timestamp - since >= (rising ? 0.016 : delay) {
            current = next
            count = 0
        }
    }
}

// Sum scheduled intervals, not time spent stalled between callbacks.
struct DetectionWindow {
    private(set) var start: Double?
    private(set) var seconds60 = 0.0
    private(set) var seconds80 = 0.0
    private(set) var seconds120 = 0.0
    private(set) var longest120 = 0.0
    private var run120 = 0.0
    private var previousTarget: Double?
    private var previousTimestamp: Double?
    private(set) var delivered120 = 0
    private(set) var delivered80 = 0
    private(set) var delivered60 = 0
    private(set) var callbacks = 0
    private(set) var targets48 = 0
    private(set) var delivered48 = 0

    mutating func sample(timestamp: Double, target: Double) {
        if start == nil { start = timestamp }
        if let previousTimestamp {
            let delta = timestamp - previousTimestamp
            if delta > 0.001, delta <= 1 {
                switch Int((1 / delta).rounded()) {
                case 115...125: delivered120 += 1
                case 78...82: delivered80 += 1
                case 58...62: delivered60 += 1
                case 48: delivered48 += 1
                default: break
                }
            }
        }
        previousTimestamp = timestamp
        let interval = target - timestamp
        if let previousTarget, abs(timestamp - previousTarget) > 0.002 { run120 = 0 }
        previousTarget = target
        guard interval > 0.001, interval <= 1 else { run120 = 0; return }
        callbacks += 1
        switch Int((1 / interval).rounded()) {
        case 115...125:
            seconds120 += interval
            run120 += interval
            longest120 = max(longest120, run120)
            return
        case 78...82: seconds80 += interval
        case 58...62: seconds60 += interval
        case 48: targets48 += 1
        default: break
        }
        run120 = 0
    }

    var summary: String {
        "scheduledMs[60=\(Int(seconds60 * 1000)),80=\(Int(seconds80 * 1000)),120=\(Int(seconds120 * 1000))] longest120ms=\(Int(longest120 * 1000)), callbacks=\(callbacks), gaps[60=\(delivered60),80=\(delivered80),120=\(delivered120)] targets48=\(targets48), gaps48=\(delivered48)"
    }
}

struct ClockRate {
    let up: Int
    let down: Int

    static func rate(_ value: Int) -> String {
        let kb = Double(value) / 1000
        return kb >= 1000 ? String(format: "%.1f MB/s", kb / 1000) : String(format: "%.0f KB/s", kb)
    }
    var text: String { "↑ \(Self.rate(up))     ↓ \(Self.rate(down))" }
}

struct ClockTraffic {
    static let waiting = "↑ — KB/s     ↓ — KB/s"
    struct Counters {
        let up: UInt32
        let down: UInt32
    }
    private var last: (Double, [String: Counters])?
    private(set) var lastPoll = -Double.infinity

    mutating func poll(_ time: Double, minimumInterval: Double = 1) -> ClockRate? {
        guard time - lastPoll >= minimumInterval else { return nil }
        lastPoll = time
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { last = nil; return nil }
        defer { freeifaddrs(first) }
        var samples: [String: Counters] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = pointer.pointee
            guard item.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = item.ifa_data else { continue }
            let name = String(cString: item.ifa_name)
            guard name == "en0" || name.hasPrefix("pdp_ip") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            samples[name] = Counters(up: counters.ifi_obytes, down: counters.ifi_ibytes)
        }
        return sample(samples, at: time)
    }

    mutating func sample(_ current: [String: Counters], at time: Double) -> ClockRate? {
        defer { last = (time, current) }
        guard let (previous, old) = last, time > previous, time - previous < 2.5,
              !current.isEmpty, old.keys == current.keys else { return nil }
        var up = 0, down = 0
        for (key, now) in current {
            // A reset and a 32-bit wrap are indistinguishable. Skip the interval.
            guard let prior = old[key], now.up >= prior.up, now.down >= prior.down else { return nil }
            up += Int(now.up - prior.up)
            down += Int(now.down - prior.down)
        }
        return ClockRate(up: Int(Double(up) / (time - previous)),
                         down: Int(Double(down) / (time - previous)))
    }
}

enum ClockWindowPreset: CGFloat, CaseIterable {
    case compact = 22
    case standard = 44
    case roomy = 72

    var size: CGSize { Self.size(for: rawValue) }

    static func size(for height: CGFloat) -> CGSize {
        let h = height.isFinite ? min(220, max(0.1, (height * 10).rounded() / 10)) : standard.rawValue
        // A hidden window keeps its original source. Only Standard has a narrow source.
        return CGSize(width: h == 0.1 ? 300 : (h == standard.rawValue ? 100 : 200), height: h)
    }
}

struct ClockSizeReference {
    let display: CGSize
    private var normalHeight: CGFloat?
    private var wideWidth: CGFloat?

    init(display: CGSize) { self.display = display }

    @discardableResult
    mutating func record(_ actual: CGSize, for request: CGSize, opening: Bool) -> Bool {
        guard display.width > 0, display.height > 0, actual.width.isFinite, actual.width > 0,
              request.width > 0, request.height > 0, actual != request, actual.height.isFinite,
              actual.height > 0 || (actual.height == 0 && request.height <= 1),
              abs(actual.height - actual.width * request.height / request.width) <= 1.5 else { return false }
        if request == ClockSizeDraft.defaultSize, opening {
            // A wide-window transition must never replace a confirmed Standard measurement.
            normalHeight = min(normalHeight ?? actual.height, actual.height)
            return true
        }
        guard request.width / request.height >= ClockWindowPreset.roomy.size.width / ClockWindowPreset.roomy.size.height
        else { return false }
        wideWidth = max(wideWidth ?? actual.width, actual.width)
        return true
    }

    func isEnlarged(_ actual: CGSize, standard: CGSize, display: CGSize) -> Bool {
        guard self.display == display, actual.width.isFinite, actual.height.isFinite,
              actual.width > 0, actual.height > 0, standard.width > 0,
              abs(actual.height - actual.width * standard.height / standard.width) <= 1.5 else { return false }
        if let normalHeight { return actual.height > normalHeight * 1.08 }
        // Roomy can open slightly narrower than its final, fully extended width.
        if let wideWidth { return actual.width >= wideWidth - 1.5 }
        return false
    }
}

enum ClockResizeAction {
    case preview, commit, preset, reset
}

struct ClockSizeDraft {
    static let defaultSize = ClockWindowPreset.size(for: ClockWindowPreset.standard.rawValue)
    private(set) var size: CGSize
    private var changed = false
    private(set) var editing = false

    init(height: CGFloat) {
        size = ClockWindowPreset.size(for: height)
    }

    @discardableResult
    mutating func update(height: CGFloat, editing: Bool) -> CGSize? {
        let previous = size
        size = ClockWindowPreset.size(for: height)
        self.editing = editing
        guard size != previous else { return nil }
        changed = true
        return editing ? size : nil
    }

    // Reselecting Standard also requests a check for an oversized system window.
    mutating func select(_ preset: ClockWindowPreset) -> CGSize {
        self = Self(height: preset.rawValue)
        return size
    }

    var pending: CGSize? { changed && !editing ? size : nil }

    mutating func takeSize() -> CGSize? {
        editing = false
        guard let pending else { return nil }
        changed = false
        return pending
    }
}

struct ClockStyle: Codable, Equatable {
    var clock = true
    var seconds = true
    var milliseconds = true
    var speed = true
    var dark = false

    static let key = "pip.self.clockStyle"
    static var saved: Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let style = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return style
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    func displayed(saver: Bool) -> Self {
        var result = self
        if saver {
            result.clock = false
            result.speed = false
        }
        result.seconds = result.clock && seconds
        result.milliseconds = result.seconds && milliseconds
        return result
    }

    func showsFractions(saver: Bool) -> Bool { clock && seconds && milliseconds && !saver }
    func showsTraffic(height: CGFloat, saver: Bool) -> Bool { speed && height >= 32 && !saver }
    // PiP lays out content at its presentation size, not at preferredContentSize.
    static func previewLayout(width: CGFloat, height: CGFloat, live: CGSize?, available: CGSize,
                              pad: Bool = false) -> (size: CGSize, factor: CGFloat) {
        let natural: CGSize
        if let live, live.width > 0, live.height > 0,
           abs(live.height - live.width * height / width) <= 1 {
            natural = live
        } else {
            let standard = CGSize(width: width, height: height) == ClockSizeDraft.defaultSize
            let limit: CGFloat = pad ? 400 : 380
            let ratio = min((standard ? (pad ? 309 : 227) : limit) / width, limit / height)
            natural = CGSize(width: width * ratio, height: height * ratio)
        }
        let factor = min(1, max(1, available.width - 20) / natural.width,
                         max(1, available.height - 12) / natural.height)
        return (CGSize(width: natural.width * factor, height: natural.height * factor), factor)
    }

    func labelSize(height: CGFloat, trafficVisible: Bool) -> CGFloat {
        if !clock && !trafficVisible { return min(34, height * 0.60) }
        return min(26, height * (trafficVisible ? 0.39 : 0.46))
    }

    func format(saver: Bool) -> String {
        seconds ? (showsFractions(saver: saver) ? "HH:mm:ss.S" : "HH:mm:ss") : "HH:mm"
    }
}


final class ClockOverlayView: UIView {
    private let lines = UIStackView()
    private let label = UILabel()
    private let speed = UILabel()
    private let formatter = DateFormatter()
    private var tier = ClockTier(maximum: UIScreen.main.maximumFramesPerSecond)
    private var lastFrame = -Double.infinity
    private var detectionWindow = DetectionWindow()
    private var detectingInBackground: Bool?
    private var labelPeak = 0
    private var traffic = ClockTraffic()
    private var lastSpeedRender = -Double.infinity
    private var height: CGFloat = 0
    private var previewFactor: CGFloat = 1
    private var configured = false
    private var saver = false
    private var style = ClockStyle.saved

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        formatter.locale = Locale(identifier: "en_US_POSIX")
        lines.axis = .vertical
        lines.distribution = .fillProportionally
        lines.frame = bounds
        lines.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        for row in [label, speed] {
            row.textAlignment = .center
            row.adjustsFontSizeToFitWidth = true
            row.minimumScaleFactor = 0.25
            row.baselineAdjustment = .alignCenters
            lines.addArrangedSubview(row)
        }
        addSubview(lines)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(height: CGFloat, hidden: Bool) {
        configure(height: height, hidden: hidden, style: .saved, saver: false)
    }

    func configure(height: CGFloat, hidden: Bool, style: ClockStyle, saver: Bool, previewFactor: CGFloat = 1) {
        let visibleStyle = style.displayed(saver: saver)
        guard !configured || self.previewFactor != previewFactor || self.height != height || self.style != visibleStyle || self.saver != saver
                || isHidden != hidden || alpha != (hidden ? 0 : 1) else { return }
        configured = true
        self.previewFactor = previewFactor
        isHidden = hidden
        alpha = hidden ? 0 : 1
        layer.opacity = hidden ? 0 : 1
        isOpaque = !hidden
        backgroundColor = hidden ? .clear : (style.dark ? UIColor(white: 0.11, alpha: 1) : .white)
        self.height = height
        self.style = visibleStyle
        self.saver = saver
        lines.isHidden = hidden || height < 12
        let ink: UIColor = style.dark ? .white : .black
        label.textColor = ink
        speed.textColor = ink.withAlphaComponent(0.8)
        speed.font = .monospacedDigitSystemFont(ofSize: min(15, height * 0.27) * previewFactor, weight: .medium)
        speed.isHidden = lines.isHidden || !style.showsTraffic(height: height, saver: saver)
        if speed.isHidden { traffic = ClockTraffic(); speed.text = nil }
        formatter.dateFormat = self.style.format(saver: saver)
        if !lines.isHidden { drawLabel(at: Date(), hz: currentHz) }
    }

    func resetReadings() {
        tier.reset()
        lastFrame = -.infinity
        detectionWindow = DetectionWindow()
        labelPeak = 0
        traffic = ClockTraffic()
        speed.text = nil
    }

    @discardableResult
    func observe(_ display: CADisplayLink, background: Bool? = nil) -> Bool {
        guard !isHidden, height > 0.15, display.timestamp > lastFrame else { return false }
        if display.timestamp - lastFrame > 0.8 || (background != nil && detectingInBackground != background) {
            tier.reset()
            detectionWindow = DetectionWindow()
            labelPeak = 0
        }
        if let background {
            detectingInBackground = background
            detectionWindow.sample(timestamp: display.timestamp, target: display.targetTimestamp)
        }
        let previous = tier.current
        lastFrame = display.timestamp
        tier.observe(timestamp: display.timestamp, target: display.targetTimestamp, backgroundDetection: background == true)
        return previous != tier.current
    }

    func logDetectionWindow(at timestamp: Double) {
        guard let start = detectionWindow.start, timestamp - start >= 5 else { return }
        AppDebugLogger.logRuntime("Detection tiers: rawPeak=\(tier.peak), labelPeak=\(labelPeak), current=\(currentHz ?? 0), background=\(detectingInBackground == true), \(detectionWindow.summary), saver=\(saver), fastRises=\(tier.fastRises)")
        detectionWindow = DetectionWindow()
        tier.clearPeak()
        labelPeak = 0
    }

    var currentHz: Int? { CACurrentMediaTime() - lastFrame < 1 ? tier.current : nil }

    @discardableResult
    func updateTraffic(mirroring source: ClockOverlayView? = nil) -> String? {
        guard !lines.isHidden, !speed.isHidden else { return nil }
        let now = CACurrentMediaTime()
        if let source, !source.speed.isHidden, now - source.traffic.lastPoll < 1.5,
           let value = source.speed.text {
            speed.text = value
        } else if now - lastSpeedRender >= 1 {
            lastSpeedRender = now
            #if SELF_ISLAND
            if #available(iOS 16.1, *), let shared = SelfIsland.shared.networkText {
                speed.text = shared
            } else {
                speed.text = traffic.poll(now)?.text ?? ClockTraffic.waiting
            }
            #else
            speed.text = traffic.poll(now)?.text ?? ClockTraffic.waiting
            #endif
        }
        return speed.text
    }

    func render(at date: Date, mirroring source: ClockOverlayView? = nil) {
        guard !lines.isHidden else { return }
        updateTraffic(mirroring: source)
        drawLabel(at: date, hz: source?.currentHz ?? currentHz)
    }

    func preview(at date: Date, from source: ClockOverlayView?, driver: CADisplayLink?) {
        if source?.currentHz == nil, let driver { observe(driver) }
        render(at: date, mirroring: source)
    }

    private func drawLabel(at date: Date, hz: Int?) {
        let size = style.labelSize(height: height, trafficVisible: !speed.isHidden) * previewFactor
        let main = style.labelText(hz: hz, date: date, formatter: formatter, size: size)
        if let hz { labelPeak = max(labelPeak, hz) }
        if label.attributedText != main { label.attributedText = main }
    }
}

extension ClockStyle {
    func labelText(hz: Int?, date: Date, formatter: DateFormatter, size: CGFloat) -> NSAttributedString {
        let rate = "\(hz ?? 60) Hz"
        let text = clock ? rate + "  │  " + formatter.string(from: date) : rate
        let main = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        ])
        if showsFractions(saver: false), main.length >= 2 {
            main.addAttribute(.font, value: UIFont.monospacedDigitSystemFont(ofSize: size * 0.66, weight: .medium),
                              range: NSRange(location: main.length - 2, length: 2))
        }
        return main
    }
}

private extension View {
    func clockOptionDisabled(_ disabled: Bool) -> some View {
        self.disabled(disabled)
            .foregroundColor(disabled ? Color(UIColor.secondaryLabel) : nil)
            .saturation(disabled ? 0 : 1)
            .opacity(disabled ? 0.65 : 1)
    }
}

private struct ClockStylePreview: UIViewRepresentable {
    let style: ClockStyle
    let height: CGFloat
    let saver: Bool
    let date: Date
    let factor: CGFloat
    let source: ClockOverlayView?
    let driver: CADisplayLink?

    func makeUIView(context: Context) -> ClockOverlayView { ClockOverlayView() }
    func updateUIView(_ view: ClockOverlayView, context: Context) {
        view.configure(height: height, hidden: false, style: style, saver: saver, previewFactor: factor)
        view.preview(at: date, from: source, driver: driver)
    }
}

// Use the actual tracking boundary; SwiftUI's editing callback can fire mid-drag.
private struct ClockDimensionSlider: UIViewRepresentable {
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let label: String
    let update: (CGFloat, Bool) -> Void

    final class Coordinator: NSObject {
        var slider: ClockDimensionSlider
        var dragging = false
        init(_ slider: ClockDimensionSlider) { self.slider = slider }

        @objc func begin(_ sender: UISlider) {
            dragging = true
            slider.update(CGFloat(sender.value), true)
        }

        @objc func change(_ sender: UISlider) {
            // Accessibility adjustments can arrive without a touch sequence.
            slider.update(CGFloat(sender.value), dragging || sender.isTracking)
        }

        @objc func finish(_ sender: UISlider) {
            guard dragging else { return }
            dragging = false
            slider.update(CGFloat(sender.value), false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        slider.isContinuous = true
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.begin), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.change), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.finish),
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.slider = self
        slider.accessibilityLabel = label
        if !context.coordinator.dragging && !slider.isTracking { slider.value = Float(value) }
    }
}

struct ClockStyleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var style = ClockStyle.saved
    @State var draft: ClockSizeDraft
    var fixedWidth: CGFloat?
    private var appearanceOnly: Bool { fixedWidth != nil }
    let saver: Bool
    let source: () -> ClockOverlayView?
    let liveSize: () -> CGSize?
    let driver: () -> CADisplayLink?
    let resize: (CGSize, ClockResizeAction) -> Void
    let changed: () -> Void

    private var width: CGFloat { fixedWidth ?? draft.size.width }
    private var height: CGFloat { draft.size.height }

    private func slide(height: CGFloat, editing: Bool) {
        if let size = draft.update(height: height, editing: editing) {
            resize(size, .preview)
        } else if !editing {
            submitSize()
        }
    }

    private func submitSize() {
        if let size = draft.takeSize() { resize(size, .commit) }
    }

    private var preview: some View {
        let h = height
        return GeometryReader { bounds in
            if h <= 0.15 {
                Label(L10n.text("已隐藏", "Hidden"), systemImage: "eye.slash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TimelineView(.periodic(from: .now, by: 0.1)) { tick in
                    let live = source()
                    let layout = ClockStyle.previewLayout(width: width, height: h,
                        live: appearanceOnly ? CGSize(width: width, height: h) : liveSize(), available: bounds.size,
                        pad: UIDevice.current.userInterfaceIdiom == .pad)
                    ClockStylePreview(style: style, height: h, saver: saver, date: tick.date,
                                      factor: layout.factor, source: live, driver: driver())
                        .frame(width: layout.size.width, height: layout.size.height)
                        .clipShape(RoundedRectangle(cornerRadius: min(34 * layout.factor, layout.size.height / 2), style: .continuous))
                        .shadow(color: Color.black.opacity(0.15), radius: 8, y: 3)
                        .animation(reduceMotion || draft.editing ? nil : .easeInOut(duration: 0.25), value: layout.size)
                }
                .position(x: bounds.size.width / 2, y: bounds.size.height / 2)
            }
        }.frame(height: 128)
    }

    private var displayed: ClockStyle { style.displayed(saver: saver) }

    private var options: some View {
        Section(header: Text(L10n.text("显示内容", "Content"))) {
            Toggle(isOn: Binding(get: { displayed.clock }, set: { style.clock = $0 })) { Label(L10n.text("显示时间", "Time"), systemImage: "clock") }
                .clockOptionDisabled(saver)
            Toggle(isOn: Binding(get: { displayed.seconds }, set: { style.seconds = $0 })) {
                Label(L10n.text("显示秒数", "Seconds"), systemImage: "timer")
            }.clockOptionDisabled(!displayed.clock)
            Toggle(isOn: Binding(get: { displayed.milliseconds }, set: { style.milliseconds = $0 })) {
                Label(L10n.text("显示毫秒", "Milliseconds"), systemImage: "stopwatch")
            }.clockOptionDisabled(!displayed.seconds)
            Toggle(isOn: Binding(get: { displayed.speed }, set: { style.speed = $0 })) {
                Label(L10n.text("上传与下载网速", "Upload & download"), systemImage: "arrow.up.arrow.down")
            }.clockOptionDisabled(saver)
            HStack {
                Label(L10n.text("窗口外观", "Appearance"), systemImage: "circle.lefthalf.filled")
                Spacer()
                ForEach([true, false], id: \.self) { dark in
                    Button { style.dark = dark } label: {
                        Circle().fill(dark ? Color(white: 0.13) : Color.white)
                            .frame(width: 24, height: 24).padding(3)
                            .overlay(Circle().stroke(style.dark == dark ? Color.blue : Color.gray.opacity(0.4), lineWidth: 2))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(dark ? L10n.text("深色", "Dark") : L10n.text("浅色", "Light"))
                }
            }
        }
    }

    private func presetTitle(_ preset: ClockWindowPreset) -> String {
        switch preset {
        case .compact: return L10n.text("紧凑", "Compact")
        case .standard: return L10n.text("标准", "Standard")
        case .roomy: return L10n.text("宽松", "Roomy")
        }
    }

    private var dimensions: some View {
        Section(header: Text(L10n.text("窗口尺寸", "Window size"))) {
            HStack(spacing: 10) {
                ForEach(ClockWindowPreset.allCases, id: \.self) { preset in
                    let chosen = height == preset.rawValue
                    let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        resize(draft.select(preset), .preset)
                    } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.2)
                                .frame(width: 34, height: preset.rawValue / 3.6)
                                .frame(height: 21)
                            Text(presetTitle(preset)).font(.subheadline.bold())
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity).frame(height: 72)
                        .foregroundColor(chosen ? .blue : .primary)
                        .background {
                            if #available(iOS 26.0, *) {
                                Color.clear.glassEffect(.regular.tint(chosen ? .blue.opacity(0.12) : nil).interactive(), in: shape)
                            } else {
                                shape.fill(chosen ? Color.blue.opacity(0.12) : Color(UIColor.secondarySystemGroupedBackground))
                            }
                        }
                        .overlay(shape.stroke(chosen ? Color.blue : Color.clear))
                        .contentShape(shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("style.preset.\(Int(preset.rawValue))")
                }
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 1, bottom: 12, trailing: 1))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            VStack(spacing: 6) {
                HStack {
                    Text(L10n.text("自定义高度", "Custom height"))
                    Spacer()
                    Text(verbatim: "\(Double(height).formatted(.number.precision(.fractionLength(0...1)))) pt")
                        .monospacedDigit().foregroundStyle(.blue)
                }
                ClockDimensionSlider(value: height, range: 0.1...220,
                                     label: L10n.text("窗口高度", "Window height")) { value, editing in
                    slide(height: value, editing: editing)
                }
            }
        }
    }

    var body: some View {
        NavigationView {
            Form {
                preview.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if !appearanceOnly { dimensions }
                options
            }
            .navigationTitle(L10n.text("样式", "Style"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        style = ClockStyle()
                        if !appearanceOnly { resize(draft.select(.standard), .reset) }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }.accessibilityLabel(L10n.text("恢复默认", "Reset"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("完成", "Done")) { dismiss() }
                }
            }
            .onDisappear { submitSize() }
            .onChange(of: style) { value in
                value.save()
                changed()
                UISelectionFeedbackGenerator().selectionChanged()
            }
        }.navigationViewStyle(.stack)
    }
}
