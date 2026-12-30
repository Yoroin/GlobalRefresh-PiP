import ActivityKit
import SwiftUI
import WidgetKit

struct LiveSpeedColumn: View {
    let bytes: Int?
    let upload: Bool
    var compact = false
    var simple = false
    var language: String?

    var body: some View {
        let speed = bytes.map { LiveSpeed($0, simple: simple) }
        let unit = speed?.unit ?? (simple ? "k" : "KB/s")
        let digits = speed?.digits ?? "—"
        let width: CGFloat = simple ? (compact ? 21 : 32) : (compact ? 30 : 42)
        VStack(spacing: 0) {
            Text(verbatim: simple ? unit : (upload ? "↑" : "↓") + unit)
                .font(.system(size: compact ? 9 : 11, weight: .medium))
            Text(verbatim: digits)
                .font(.system(size: compact ? 10 : 15, weight: .semibold))
                .monospacedDigit()
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .frame(width: width, height: compact ? 25 : 33)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeterLanguage.text(upload ? "上传速度" : "下载速度", language: language) + " " + digits + " " + unit)
    }
}

@available(iOS 16.1, *)
struct LiveMetricText: View {
    let state: MeterSnapshot
    enum Layout { case island, standalone, paired }
    var layout: Layout = .island

    private func size(island: CGFloat, standalone: CGFloat, paired: CGFloat) -> CGFloat {
        switch layout {
        case .island: return island
        case .standalone: return standalone
        case .paired: return paired
        }
    }

    var body: some View {
        Group {
            switch state.liveMetric {
            case .refresh:
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: state.hz.map(String.init) ?? "—")
                        .font(.system(size: size(island: 38, standalone: 30, paired: 25), weight: .bold, design: .rounded))
                    Text(verbatim: "Hz")
                        .font(.system(size: size(island: 20, standalone: 16, paired: 15), weight: .semibold))
                        .foregroundColor(.white.opacity(0.82))
                }
                .accessibilityElement(children: .combine)
            case .network, .simpleNetwork:
                HStack(spacing: layout == .paired ? 8 : 12) {
                    speed(state.network?.last?.up, upload: true)
                    Rectangle().fill(.secondary.opacity(0.35))
                        .frame(width: 1, height: size(island: 39, standalone: 34, paired: 29))
                    speed(state.network?.last?.down, upload: false)
                }
            case .clock, .millisecondClock:
                if layout == .paired {
                    ViewThatFits(in: .horizontal) {
                        clock(size: 22)
                        clock(size: 20)
                        clock(size: 18)
                    }
                } else {
                    clock(size: layout == .island ? 34 : 28)
                }
            }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
    }

    private func speed(_ bytes: Int?, upload: Bool) -> some View {
        let simple = state.liveMetric == .simpleNetwork
        let value = bytes.map { LiveSpeed($0, simple: simple) }
        let digits = value?.digits ?? "—"
        let unit = value?.unit ?? (simple ? "k" : "KB/s")
        let title = MeterLanguage.text(upload ? "上传速度" : "下载速度", language: state.language)
        let stacked = simple || layout == .paired
        return VStack(spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: upload ? "arrow.up" : "arrow.down")
                    .foregroundStyle(upload ? Color.mint : .cyan)
                Text(verbatim: stacked ? unit : title)
            }
            .font(.system(size: size(island: 15, standalone: 14, paired: 12), weight: .semibold))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: digits)
                    .font(.system(size: size(island: 30, standalone: 25, paired: 21), weight: .bold, design: .rounded))
                if !stacked {
                    Text(verbatim: unit).font(.system(size: layout == .island ? 14 : 13, weight: .medium)).foregroundColor(.white.opacity(0.82))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " " + digits + " " + unit)
    }

    @ViewBuilder private func clock(size: CGFloat) -> some View {
        // System clock fields expand to fill the proposed width. Reserve each field
        // independently so the red fraction stays next to the last second.
        if #available(iOS 18.0, *) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(.currentDate, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .environment(\.locale, Locale(identifier: "en_GB"))
                    .multilineTextAlignment(.trailing)
                    .frame(width: ceil(size * 4.6), alignment: .trailing)
                if state.liveMetric == .millisecondClock {
                    LiveMilliseconds(size: size * 0.65)
                        .multilineTextAlignment(.leading)
                        .frame(width: ceil(size * 1.48), alignment: .leading)
                }
            }
        } else {
            Text(Calendar.current.startOfDay(for: state.captured), style: .timer)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .frame(width: ceil(size * 4.6))
        }
    }
}

@available(iOS 18.0, *)
struct LiveMilliseconds: View {
    let size: CGFloat

    var body: some View {
        // Let the system clock drive fractional digits, not ActivityKit updates from the app.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: ".")
            Text(.currentDate, format: .dateTime.secondFraction(.fractional(3)))
                .contentTransition(.identity)
        }
        .font(.system(size: size, weight: .semibold))
        .monospacedDigit().lineLimit(1)
        .foregroundStyle(.red)
    }
}

@available(iOS 18.0, *)
private func elapsedDigits(_ start: Date) -> Text {
    Text(.durationOffset(to: start), format: .time(pattern: .hourMinuteSecond(padHourToLength: 2)))
}

struct ElapsedTime: View {
    let start: Date
    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                elapsedDigits(start)
                    .contentTransition(.numericText(countsDown: true))
            } else {
                Text(start, style: .timer)
            }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
    }
}

@available(iOS 16.1, *)
struct LiveBanner: View {
    let state: MeterSnapshot
    let start: Date
    let stale: Bool
    var preview = false

    var body: some View {
        row
            .foregroundColor(.white)
            .activityBackgroundTint(Color(red: 0.055, green: 0.15, blue: 0.23).opacity(0.38))
    }

    private var running: Bool { state.started != nil }

    private var lastConfirmedDuration: Duration? {
        guard stale, state.liveMetric.isRefresh, let started = state.started else { return nil }
        let seconds = state.captured.timeIntervalSince(started)
        return seconds >= 0 ? .seconds(seconds) : nil
    }

    private func text(_ key: String) -> String {
        MeterLanguage.text(key, language: state.language)
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: state.liveSymbol)
            if !running || !compact {
                Text(verbatim: "GlobalRefresh").fontWeight(.bold)
            }
            if running {
                Circle().fill(state.suspended || stale ? Color.orange : .green).frame(width: 7, height: 7)
                Text(stale ? text("待确认") : preview ? text("运行中") : state.liveStatus)
                    .fontWeight(.medium)
            }
            Spacer(minLength: 0)
            Group {
                if lastConfirmedDuration != nil {
                    Text(String(format: text("更新于 %@"), timestamp(state.captured)))
                } else if running {
                    Text(String(format: text("开始于 %@"), timestamp(start)))
                } else if let date = state.liveSampleDate {
                    if compact {
                        Image(systemName: "clock.arrow.circlepath")
                        Text(verbatim: timestamp(date))
                    } else {
                        Text(text("最近采样") + " " + timestamp(date))
                    }
                } else {
                    Text(compact ? text(state.liveMetric.isClock ? "时分秒" : state.liveMetric.isNetwork ? "上下行网速" : "刷新率") : state.liveStatus)
                }
            }
            .monospacedDigit()
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.white.opacity(0.84))
        }
        .font(.system(size: 14))
    }

    var row: some View {
        VStack(spacing: 7) {
            ViewThatFits(in: .horizontal) {
                header(compact: false)
                header(compact: true)
            }
            HStack(spacing: 8) {
                if !stale && state.hasLiveValue {
                    LiveMetricText(state: state, layout: running ? .paired : .standalone)
                } else {
                    Text(text(stale && !running && state.liveMetric.isNetwork ? "待更新" : "暂无采样"))
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.secondary)
                }
                if running {
                    Spacer(minLength: 0)
                    if stale && lastConfirmedDuration == nil {
                        Text(String(format: text("更新于 %@"), timestamp(state.captured)))
                            .font(.system(size: 14)).monospacedDigit()
                    } else {
                        Group {
                            if let elapsed = lastConfirmedDuration {
                                Text(elapsed, format: .time(pattern: .hourMinuteSecond(
                                    padHourToLength: 2, roundFractionalSeconds: .towardZero)))
                                    .monospacedDigit().foregroundColor(.white.opacity(0.8))
                            } else {
                                ElapsedTime(start: start)
                            }
                        }
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 113, alignment: .trailing)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 35)
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

@available(iOS 16.1, *)
private struct IslandRefreshReading: View {
    let hz: Int?
    let showsUnit: Bool

    var body: some View {
        // Keep the same three-digit slot through 120 -> 60 and missing samples.
        HStack(spacing: 2) {
            Text(verbatim: hz.map(String.init) ?? "—")
                .monospacedDigit()
                .frame(width: showsUnit ? 24 : 21, alignment: showsUnit ? .trailing : .center)
            if showsUnit {
                Text(verbatim: "Hz").fixedSize()
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }
}

private extension EnvironmentValues {
    var meterNarrowIsland: Bool {
        if #available(iOS 27.0, *) { return isDynamicIslandLimitedInWidth }
        return false
    }
}

@available(iOS 16.1, *)
private struct IslandCompactReading: View {
    enum Position { case leading, trailing, minimal }

    let state: MeterSnapshot
    let stale: Bool
    let position: Position
    @Environment(\.meterNarrowIsland) private var limited
    private var leading: Bool { position == .leading }
    private var minimal: Bool { position == .minimal }
    private var metric: LiveMetric { state.liveMetric }

    var body: some View {
        if limited || minimal {
            narrow
        } else {
            regular
        }
    }

    private var pending: String {
        let speed = state.started == nil && metric.isNetwork
        return MeterLanguage.text(speed ? "待更新" : "待确认", language: state.language)
    }

    private var symbol: some View {
        Image(systemName: state.started == nil && state.liveSampleDate != nil ? "clock.arrow.circlepath" : state.liveSymbol)
            .foregroundStyle(state.suspended || stale ? .orange : .mint)
    }

    @ViewBuilder private var regular: some View {
        if stale {
            if leading { symbol } else { Text(pending).font(.caption2) }
        } else if metric.isNetwork {
            LiveSpeedColumn(bytes: leading ? state.network?.last?.up : state.network?.last?.down,
                            upload: leading, compact: true, simple: metric == .simpleNetwork, language: state.language)
        } else if #available(iOS 18, *), metric.isClock {
            if leading {
                Text(.currentDate, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .multilineTextAlignment(.trailing).frame(width: 35, alignment: .trailing)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(.currentDate, format: .dateTime.second(.twoDigits))
                        .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    if metric == .millisecondClock { LiveMilliseconds(size: 9) }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: metric == .millisecondClock ? 37 : 17, alignment: .leading)
            }
        } else if leading {
            symbol
        } else if metric.isClock {
            Text(Calendar.current.startOfDay(for: state.captured), style: .timer)
                .font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 52)
        } else {
            IslandRefreshReading(hz: state.hz, showsUnit: true)
        }
    }

    // In a crowded island each compact side must fit a 28 pt circle.
    private var narrow: some View {
        ViewThatFits(in: .horizontal) {
            roundReading
            roundReading.scaleEffect(0.82).frame(width: 21, height: 19)
        }
    }

    private var roundReading: some View {
        Group {
            if stale {
                if leading { symbol } else {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                        .accessibilityLabel(pending)
                }
            } else if metric.isNetwork {
                if minimal {
                    VStack(spacing: 0) {
                        speed(upload: true)
                        speed(upload: false)
                    }
                } else {
                    speed(upload: leading)
                }
            } else if #available(iOS 18, *), metric.isClock {
                clock
            } else if leading || metric.isClock {
                symbol
            } else if minimal {
                IslandRefreshReading(hz: state.hz, showsUnit: false)
            } else {
                VStack(spacing: 0) {
                    Text(verbatim: state.hz.map(String.init) ?? "—").font(.system(size: 10, weight: .semibold))
                    Text(verbatim: "Hz").font(.system(size: 7, weight: .medium))
                }
            }
        }
        .font(.system(size: 13, weight: .medium)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.75)
        .multilineTextAlignment(.center)
        .frame(width: 25, height: 22)
    }

    @available(iOS 18, *)
    private var clock: some View {
        let fraction = metric == .millisecondClock
        return VStack(spacing: 0) {
            if leading || (minimal && !fraction) {
                Text(.currentDate, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.system(size: minimal ? 7.5 : 8.5, weight: .semibold))
                    .frame(width: minimal ? 21 : 25)
            }
            if !leading {
                Text(.currentDate, format: .dateTime.second(.twoDigits))
                    .font(.system(size: minimal || fraction ? 10 : 13, weight: .semibold))
                if fraction {
                    LiveMilliseconds(size: 8).frame(width: 19)
                }
            }
        }
        .environment(\.locale, Locale(identifier: "en_GB"))
    }

    private func speed(upload: Bool) -> some View {
        let bytes = upload ? state.network?.last?.up : state.network?.last?.down
        let simple = metric == .simpleNetwork
        let speed = bytes.map { LiveSpeed($0, simple: simple) }
        let unit = speed?.unit ?? (simple ? "k" : "KB/s")
        let digits = speed?.digits ?? "—"
        let arrow = upload ? "↑" : "↓"
        return Group {
            if minimal {
                Text(verbatim: arrow + digits + unit.prefix(1))
                    .font(.system(size: 7, weight: .semibold).width(.condensed))
                    .minimumScaleFactor(0.65)
            } else {
                VStack(spacing: 0) {
                    Text(verbatim: simple ? unit : arrow + unit).font(.system(size: 7, weight: .medium))
                    Text(verbatim: digits).font(.system(size: 10, weight: .semibold))
                }
            }
        }
        .frame(width: minimal ? 22 : 21)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeterLanguage.text(upload ? "上传速度" : "下载速度", language: state.language) + " " + digits + " " + unit)
    }
}

@available(iOS 16.1, *)
struct LiveMeter: Widget {
    private func stale(_ context: ActivityViewContext<MeterActivity>) -> Bool {
        guard let deadline = context.state.liveDeadline else { return false }
        if #available(iOS 16.2, *), context.isStale { return true }
        return Date().timeIntervalSince(deadline) >= 0
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeterActivity.self) { context in
            LiveBanner(state: context.state, start: context.state.started ?? context.state.captured, stale: stale(context))
        } dynamicIsland: { context in
            let isStale = stale(context)
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    let metric = state.liveMetric
                    let title = metric.isClock ? "时分秒" : metric.isNetwork ? "网速" : "刷新率"
                    let label = state.started == nil ? MeterLanguage.text(title, language: state.language) : state.liveStatus
                    HStack(spacing: 5) {
                        Image(systemName: state.liveSymbol)
                        Text(isStale ? MeterLanguage.text("待更新", language: state.language) : label)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(state.suspended || isStale ? .orange : .mint)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.leading, 11)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !isStale, let start = state.started {
                        ElapsedTime(start: start).font(.system(size: 17, weight: .semibold, design: .rounded))
                            .multilineTextAlignment(.trailing).frame(width: 96, alignment: .trailing)
                            .padding(.trailing, 11)
                    } else if let date = state.liveSampleDate ?? (isStale ? state.captured : nil) {
                        Label {
                            Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
                        } icon: { Image(systemName: "clock.arrow.circlepath") }
                            .font(.system(size: 14, weight: .medium)).monospacedDigit().lineLimit(1)
                            .padding(.trailing, 11)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Group {
                        if !isStale && state.hasLiveValue {
                            LiveMetricText(state: state)
                        } else if let help = state.networkHelp(stale: isStale) {
                            VStack(spacing: 4) {
                                Text(help.title).font(.system(size: 16, weight: .semibold))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Text(help.detail).font(.system(size: 13))
                                    .foregroundColor(.white.opacity(0.78))
                                    .lineLimit(2).minimumScaleFactor(0.9)
                            }
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                        } else {
                            Text(MeterLanguage.text("暂无采样", language: state.language))
                                .font(.headline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.vertical, 5)
                }
            } compactLeading: {
                IslandCompactReading(state: state, stale: isStale, position: .leading)
            } compactTrailing: {
                IslandCompactReading(state: state, stale: isStale, position: .trailing)
            } minimal: {
                IslandCompactReading(state: state, stale: isStale, position: .minimal)
            }
        }
    }
}
