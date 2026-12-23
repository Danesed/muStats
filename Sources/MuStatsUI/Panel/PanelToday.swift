import SwiftUI
import MuStatsKit

/// A stretch of the day worth remembering: the CPU pinned, memory under pressure, the
/// machine running hot. Read from the day's minute buckets the charts already keep,
/// so finding them costs a walk over three series and no sampling of its own.
struct PanelEvent: Equatable, Identifiable {
    enum Kind: Hashable { case cpu, memory, heat }
    struct ID: Hashable {
        let kind: Kind
        let start: Date
    }

    var kind: Kind
    var level: PanelAlertLevel
    var start: Date
    var end: Date
    /// The highest minute mean in the stretch, in the series' own unit.
    var peak: Double
    /// Where the peak sits in the day, 0 at its oldest minute and 1 at now.
    var position: Double
    /// The process named most often across the stretch's minutes.
    var culprit: String?

    var id: ID { ID(kind: kind, start: start) }

    var module: PanelModule {
        switch kind {
        case .cpu: return .cpu
        case .memory: return .memory
        case .heat: return .thermal
        }
    }

    /// The same stretch once it is over, for the line that says what was missed.
    func pastTitle(using formatter: MetricFormatter) -> String {
        switch kind {
        case .cpu: return String(localized: "CPU reached \(formatter.percent(peak))")
        case .memory: return String(localized: "Memory pressure reached \(formatter.percent(peak))")
        case .heat: return String(localized: "Temperature reached \(formatter.temperature(peak))")
        }
    }

    func title(using formatter: MetricFormatter) -> String {
        switch kind {
        case .cpu: return String(localized: "CPU at \(formatter.percent(peak))")
        case .memory: return String(localized: "Memory pressure \(formatter.percent(peak))")
        case .heat: return String(localized: "High temperature: \(formatter.temperature(peak))")
        }
    }
}

enum PanelEvents {
    /// Minute means, not highs: a single busy second is not an event, a minute spent
    /// above the line is. Set above the panel's live thresholds, so the day keeps
    /// only what stood out from an ordinary working day.
    struct Rule {
        let key: SeriesKey
        let kind: PanelEvent.Kind
        let warning: Double
        let critical: Double
        /// The series whose notes name the process behind this one.
        let notes: SeriesKey
    }

    static let rules = [
        Rule(key: .cpuTotal, kind: .cpu, warning: 0.80, critical: 0.95, notes: .cpuTotal),
        Rule(key: .memoryPressure, kind: .memory, warning: 0.70, critical: 0.85, notes: .memoryUsed),
        Rule(key: .cpuTemperature, kind: .heat, warning: 85, critical: 95, notes: .cpuTotal),
    ]

    /// Shorter than this, a stretch is a spike, and the chart already shows those.
    static let minimumMinutes = 2
    /// Minutes below the line that still count as the same stretch.
    static let bridgedMinutes = 2
    /// The day holds more than the card can, so it keeps the newest.
    static let limit = 5

    static func detect(in day: MinuteHistory) -> [PanelEvent] {
        var events: [PanelEvent] = []
        for rule in rules {
            events += detect(series: day.series(rule.key), notes: day.series(rule.notes), rule: rule)
        }
        return Array(events.sorted { $0.start < $1.start }.suffix(limit))
    }

    static func detect(series: MinuteSeries, notes: MinuteSeries, rule: Rule) -> [PanelEvent] {
        let count = series.counts.count
        guard count > 1 else { return [] }
        var events: [PanelEvent] = []
        var run: Range<Int>?
        var quiet = 0

        func date(of index: Int) -> Date {
            series.end.addingTimeInterval(-Double(count - index) * series.bucketDuration)
        }

        func close() {
            guard let range = run, range.count >= minimumMinutes else { return }
            var peakIndex = range.lowerBound
            var names: [String: Int] = [:]
            for i in range where series.counts[i] > 0 {
                if series.averages[i] > series.averages[peakIndex] { peakIndex = i }
                if let name = notes.notes[i] { names[name, default: 0] += 1 }
            }
            let peak = Double(series.averages[peakIndex])
            events.append(PanelEvent(
                kind: rule.kind,
                level: peak >= rule.critical ? .critical : .warning,
                start: date(of: range.lowerBound),
                end: date(of: range.upperBound),
                peak: peak,
                position: Double(peakIndex) / Double(count - 1),
                culprit: names.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key))
        }

        for i in 0..<count {
            let above = series.counts[i] > 0 && Double(series.averages[i]) >= rule.warning
            if above {
                run = (run?.lowerBound ?? i)..<(i + 1)
                quiet = 0
            } else if run != nil {
                quiet += 1
                if quiet > bridgedMinutes {
                    close()
                    run = nil
                    quiet = 0
                }
            }
        }
        close()
        return events
    }
}

/// The processes busiest today, worked out again only when the history has moved on.
final class PanelLeadersCache {
    private var revision: UInt64?
    private var cached: [(name: String, buckets: Int)] = []

    func leaders(in day: MinuteHistory, revision: UInt64) -> [(name: String, buckets: Int)] {
        if self.revision != revision {
            cached = day.leaders(.cpu, count: 4)
            self.revision = revision
        }
        return cached
    }
}

final class PanelEventsCache {
    private var revision: UInt64?
    private var cached: [PanelEvent] = []

    func events(in day: MinuteHistory, revision: UInt64) -> [PanelEvent] {
        if self.revision != revision {
            cached = PanelEvents.detect(in: day)
            self.revision = revision
        }
        return cached
    }
}

struct PanelEventPinGroup: Identifiable {
    struct Entry {
        let index: Int
        let event: PanelEvent
    }

    var entries: [Entry]
    var id: Int { entries.map(\.index).min() ?? 0 }
    var label: String { entries.map(\.index).sorted().map(String.init).joined(separator: ",") }
    var level: PanelAlertLevel { entries.map(\.event.level).max() ?? .none }
    var width: CGFloat { max(13, CGFloat(label.count) * 5 + 4) }

    func center(in plotWidth: CGFloat) -> CGFloat {
        let position = entries.reduce(0) { $0 + $1.event.position } / Double(entries.count)
        return min(max(CGFloat(position) * plotWidth, width / 2), max(width / 2, plotWidth - width / 2))
    }

    static func grouped(_ events: [PanelEvent], plotWidth: CGFloat) -> [PanelEventPinGroup] {
        let entries = events.enumerated().map { Entry(index: $0.offset + 1, event: $0.element) }
            .sorted { $0.event.position < $1.event.position }
        var groups: [PanelEventPinGroup] = []
        for entry in entries {
            groups.append(PanelEventPinGroup(entries: [entry]))
            while groups.count > 1 {
                let right = groups[groups.count - 1]
                let left = groups[groups.count - 2]
                guard left.center(in: plotWidth) + left.width / 2 + 2 >=
                        right.center(in: plotWidth) - right.width / 2 else { break }
                groups.removeLast(2)
                groups.append(PanelEventPinGroup(entries: left.entries + right.entries))
            }
        }
        return groups
    }
}

/// The day at a glance: the CPU's 24 hours with the events pinned on it, and a line
/// per event underneath. Its own card, and one the user can turn off.
struct PanelTodayCard: View {
    let engine: MetricsEngine
    let settings: SettingsStore
    let open: (PanelModule) -> Void

    @Environment(\.metricFormatter) private var formatter
    /// Where the pointer is over the chart, 0 at the oldest minute and 1 at now.
    /// Kept as a position rather than a date so the minute under a still pointer
    /// keeps up as the day moves.
    @State private var cursor: CGFloat?
    @State private var eventsCache = PanelEventsCache()
    @State private var leadersCache = PanelLeadersCache()

    private static let plotHeight: CGFloat = 52
    private static let pin: CGFloat = 13
    /// The rows under the chart take the same height whether they list the day's
    /// events or the minute under the pointer, so moving onto the chart never
    /// resizes the panel.
    private static let detailHeight: CGFloat = 110

    var body: some View {
        let parts = settings.settings.panel.visibleToday
        let events = parts.contains(.events)
            ? eventsCache.events(in: engine.dayHistory, revision: engine.dayHistoryRevision) : []
        VStack(alignment: .leading, spacing: Design.Space.xs) {
            if let place = parts.firstIndex(of: .chart) {
                // The minute under the pointer takes the room of the lists after the chart,
                // or of the ones before it when it is last.
                let before = Array(parts[..<place]), after = Array(parts[(place + 1)...])
                if after.isEmpty, !before.isEmpty { detail(before, events) } else { lists(before, events) }
                chart(events, countsEvents: parts.contains(.events))
                if !after.isEmpty || before.isEmpty { detail(after, events) }
            } else {
                lists(parts, events)
            }
        }
        .padding(.horizontal, Design.Space.m)
        .padding(.vertical, Design.Space.s)
    }

    @ViewBuilder
    private func chart(_ events: [PanelEvent], countsEvents: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            PanelSectionLabel("CPU, last 24 hours")
            Spacer()
            if countsEvents { count(events) }
        }
        if let series = PanelModule.cpu.historySeries {
            HistorySilhouette(series, day: engine.dayHistory,
                              usualFrom: settings.settings.panel.shows(.moduleUsual)
                                  ? engine.monthHistory : nil,
                              tint: Design.Palette.secondaryText,
                              style: settings.settings.charts.style,
                              height: Self.plotHeight)
                .overlay(alignment: .topLeading) { pins(events) }
                .overlay { scrubber }
                .padding(.top, Self.pin / 2)
            axis
        }
    }

    private func count(_ events: [PanelEvent]) -> some View {
        Text(events.isEmpty ? String(localized: "No warnings")
             : events.count == 1 ? String(localized: "1 event")
             : String(localized: "\(events.count) events"))
            .font(Design.Text.caption)
            .foregroundStyle(Design.Palette.tertiaryText)
    }

    /// The lists beside the chart, in a height that holds the minute under the pointer too.
    private func detail(_ parts: [TodayPart], _ events: [PanelEvent]) -> some View {
        VStack(alignment: .leading, spacing: Design.Space.xxs) {
            if let date = cursorDate {
                PanelMomentCard(moment: PanelMoment(day: engine.dayHistory, at: date,
                                                    formatter: formatter))
            } else {
                ForEach(parts) { part in
                    switch part {
                    case .chart: EmptyView()
                    case .events: eventRows(events)
                    case .processes:
                        // The room the events leave: a header, the hint and the rows.
                        let taken = parts.contains(.events) ? events.count : 0
                        busiest(Int((Self.detailHeight - 36 - CGFloat(taken) * 20) / 17))
                    }
                }
                Spacer(minLength: 0)
                Text("Point at the chart to see any minute of the day.")
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.tertiaryText)
            }
        }
        .frame(height: Self.detailHeight, alignment: .top)
    }

    /// The lists where there is no pointer to answer to: as tall as they are.
    @ViewBuilder
    private func lists(_ parts: [TodayPart], _ events: [PanelEvent]) -> some View {
        ForEach(parts) { part in
            VStack(alignment: .leading, spacing: Design.Space.xxs) {
                switch part {
                case .chart: EmptyView()
                case .events:
                    HStack(alignment: .firstTextBaseline) {
                        PanelSectionLabel("Events")
                        Spacer()
                        // The chart says it when there is one.
                        if !settings.settings.panel.visibleToday.contains(.chart) || events.isEmpty { count(events) }
                    }
                    eventRows(events)
                case .processes: busiest(4)
                }
            }
        }
    }

    private func eventRows(_ events: [PanelEvent]) -> some View {
        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
            eventRow(event, number: index + 1)
        }
    }

    /// The minute the pointer is on: the middle of its bucket, so the reading is
    /// that minute's and not the one before it.
    private var cursorDate: Date? {
        guard let cursor, let newest = engine.dayHistory.newestBucket else { return nil }
        let capacity = engine.dayHistory.capacity
        let position = Int((cursor * CGFloat(capacity - 1)).rounded())
        return engine.dayHistory.date(ofBucket: newest - (capacity - 1) + position)
            .addingTimeInterval(engine.dayHistory.bucketDuration / 2)
    }

    /// A hairline under the pointer, and the hover that moves it.
    private var scrubber: some View {
        GeometryReader { proxy in
            let rect = ChartLayout.plotRect(in: proxy.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let point) where rect.width > 0:
                            cursor = min(max((point.x - rect.minX) / rect.width, 0), 1)
                        default:
                            cursor = nil
                        }
                    }
                if let cursor {
                    Rectangle()
                        .fill(Design.Palette.primaryText.opacity(0.55))
                        .frame(width: Design.Space.hairline, height: rect.height)
                        .offset(x: rect.minX + rect.width * cursor, y: rect.minY)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func pins(_ events: [PanelEvent]) -> some View {
        GeometryReader { proxy in
            let rect = ChartLayout.plotRect(in: proxy.size)
            ForEach(PanelEventPinGroup.grouped(events, plotWidth: rect.width)) { group in
                Text(group.label)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(width: group.width, height: Self.pin)
                    .background(Capsule().fill(group.level.color ?? Design.Palette.secondaryText))
                    .position(x: rect.minX + group.center(in: rect.width), y: 0)
            }
        }
        .accessibilityHidden(true)
    }

    private func number(_ n: Int, level: PanelAlertLevel) -> some View {
        Text("\(n)")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.85))
            .frame(width: Self.pin, height: Self.pin)
            .background(Circle().fill(level.color ?? Design.Palette.secondaryText))
    }

    private var axis: some View {
        let day = engine.dayHistory
        let end = day.newestBucket.map { day.date(ofBucket: $0 + 1) } ?? Date()
        let labels = HistoryAxis.labels(span: 86_400, end: end)
        return HStack {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                if index > 0 { Spacer(minLength: 0) }
                Text(label)
                    .font(Design.Text.micro)
                    .foregroundStyle(Design.Palette.tertiaryText)
            }
        }
        .accessibilityHidden(true)
    }

    /// The processes that were on top in the most minutes, as many as there is room for.
    @ViewBuilder
    private func busiest(_ room: Int) -> some View {
        let leaders = leadersCache.leaders(in: engine.dayHistory, revision: engine.dayHistoryRevision)
        if room > 0, !leaders.isEmpty {
            PanelSectionLabel("Most active processes").padding(.top, Design.Space.xs)
            ForEach(leaders.prefix(room), id: \.name) { app in
                HStack(spacing: Design.Space.m) {
                    Text(verbatim: app.name)
                        .font(Design.Text.label)
                        .foregroundStyle(Design.Palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(formatter.uptime(TimeInterval(app.buckets) * engine.dayHistory.bucketDuration))
                        .font(Design.Text.caption.monospacedDigit())
                        .foregroundStyle(Design.Palette.secondaryText)
                }
                .frame(height: 15)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func eventRow(_ event: PanelEvent, number n: Int) -> some View {
        Button { open(event.module) } label: {
            HStack(spacing: Design.Space.s) {
                number(n, level: event.level)
                Text(HistoryAxis.clock(event.start))
                    .font(Design.Text.caption.monospacedDigit())
                    .foregroundStyle(Design.Palette.tertiaryText)
                    .frame(width: 38, alignment: .leading)
                Text(event.title(using: formatter))
                    .font(Design.Text.label)
                    .foregroundStyle(Design.Palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: Design.Space.s)
                Text([event.culprit, formatter.duration(event.end.timeIntervalSince(event.start))]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens \(event.module.label)")
    }
}

/// One minute of the day, read back from the minute history: what the panel would
/// have said then. Built for the cursor over the day chart, so it reads single cells
/// and allocates nothing per series.
struct PanelMoment: Equatable {
    struct Row: Equatable {
        var label: String
        var value: String
        /// The process behind the minute's high, where one was named.
        var culprit: String?
    }

    var date: Date
    var rows: [Row]

    init(day: MinuteHistory, at date: Date, formatter: MetricFormatter) {
        self.date = date
        var rows: [Row] = []
        func value(_ key: SeriesKey) -> Double? { day.average(key, at: date) }
        if let cpu = value(.cpuTotal) {
            rows.append(Row(label: "CPU", value: formatter.percent(cpu),
                            culprit: day.note(.cpu, at: date)?.name))
        }
        if let memory = value(.memoryUsed) {
            // Pressure only when it says something: half or more.
            let pressure = value(.memoryPressure).flatMap { $0 >= 0.5 ? $0 : nil }
            rows.append(Row(label: "Memory",
                            value: formatter.percent(memory)
                                + (pressure.map { String(localized: " · pressure \(formatter.percent($0))") } ?? ""),
                            culprit: day.note(.memory, at: date)?.name))
        }
        if let gpu = value(.gpuUtilization) {
            rows.append(Row(label: "GPU", value: formatter.percent(gpu)))
        }
        if let celsius = value(.cpuTemperature) {
            rows.append(Row(label: "Temperature", value: formatter.temperature(celsius)))
        }
        let down = value(.networkDownload), up = value(.networkUpload)
        if down != nil || up != nil {
            rows.append(Row(label: "Network",
                            value: "↓ \(formatter.networkRate(down ?? 0))  ↑ \(formatter.networkRate(up ?? 0))"))
        }
        let watts = value(.systemWatts), charge = value(.batteryPercent)
        if watts != nil || charge != nil {
            let plugged = (value(.batteryPlugged) ?? 0) >= 0.5
            let parts = [watts.map { formatter.watts($0) },
                         charge.map { formatter.percent($0) + (plugged ? String(localized: " charging") : "") }]
            rows.append(Row(label: "Power", value: parts.compactMap { $0 }.joined(separator: " · ")))
        }
        self.rows = rows
    }

    /// No row at all: the Mac was asleep, off, or μStats was not running.
    var isEmpty: Bool { rows.isEmpty }
}

/// The minute under the pointer, set in the rows the day's events otherwise use.
struct PanelMomentCard: View {
    let moment: PanelMoment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(HistoryAxis.clock(moment.date))
                .font(Design.Text.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Design.Palette.primaryText)
                .frame(height: 15)
            if moment.isEmpty {
                Text("No readings. The Mac was asleep, or μStats was not running.")
                    .font(Design.Text.caption)
                    .foregroundStyle(Design.Palette.secondaryText)
            }
            ForEach(moment.rows, id: \.label) { row in
                HStack(alignment: .firstTextBaseline, spacing: Design.Space.s) {
                    Text(localizing: row.label)
                        .font(Design.Text.caption)
                        .foregroundStyle(Design.Palette.secondaryText)
                    Spacer(minLength: Design.Space.s)
                    if let culprit = row.culprit {
                        Text(culprit)
                            .font(Design.Text.caption)
                            .foregroundStyle(Design.Palette.tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(row.value)
                        .font(Design.Text.value)
                        .foregroundStyle(Design.Palette.primaryText)
                        .lineLimit(1)
                }
                .frame(height: 15)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
