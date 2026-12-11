import AppKit
import SwiftUI

// MARK: - 1. Smooth Glassy Area Chart (uipkge.dev Area Chart inspired)

/// Curvilinear smooth area chart with specular liquid glass gradient fill
/// and reference gridlines for telemetry time-series (CPU, Network, Memory).
public struct GlassyAreaChart: View {
    public let data: [Double] // Values normalized 0.0 ... 1.0 or custom max
    public let tint: Color
    public let secondaryTint: Color?
    public let threshold: Double? // Optional reference line (e.g. 0.8 for 80% warning)
    public let showGrid: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        data: [Double],
        tint: Color = UI.statsAccent,
        secondaryTint: Color? = nil,
        threshold: Double? = nil,
        showGrid: Bool = true
    ) {
        self.data = data
        self.tint = tint
        self.secondaryTint = secondaryTint
        self.threshold = threshold
        self.showGrid = showGrid
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                // Background subtle grid
                if showGrid {
                    VStack(spacing: 0) {
                        ForEach(0..<4) { _ in
                            Spacer()
                            Divider()
                                .opacity(0.15)
                        }
                    }
                }

                // Reference Threshold Line
                if let th = threshold, th > 0, th <= 1.0 {
                    let thY = h * CGFloat(1.0 - th)
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: thY))
                        p.addLine(to: CGPoint(x: w, y: thY))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.orange.opacity(0.6))
                }

                if data.count >= 2 {
                    // Smooth Area Gradient Fill
                    areaPath(width: w, height: h)
                        .fill(
                            LinearGradient(
                                colors: [
                                    tint.opacity(0.38),
                                    (secondaryTint ?? tint).opacity(0.12),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    // Crisp Top Line Stroke
                    linePath(width: w, height: h)
                        .stroke(
                            LinearGradient(
                                colors: [tint, secondaryTint ?? tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                        )

                    // Current Value Endpoint Glow & Halo
                    if let lastVal = data.last {
                        let pt = CGPoint(x: w, y: h * CGFloat(1.0 - min(1.0, max(0.0, lastVal))))
                        Circle()
                            .strokeBorder(tint.opacity(0.38), lineWidth: 1.5)
                            .frame(width: 11, height: 11)
                            .position(pt)
                        Circle()
                            .fill(tint)
                            .frame(width: 5, height: 5)
                            .position(pt)
                    }
                }
            }
            .animation(reduceMotion ? nil : UI.Motion.settle, value: data)
        }
    }

    private func points(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard data.count >= 2 else { return [] }
        let step = width / CGFloat(data.count - 1)
        return data.enumerated().map { index, val in
            let clamped = min(1.0, max(0.0, val))
            let x = CGFloat(index) * step
            let y = height * CGFloat(1.0 - clamped)
            return CGPoint(x: x, y: y)
        }
    }

    private func linePath(width: CGFloat, height: CGFloat) -> Path {
        let pts = points(width: width, height: height)
        guard pts.count >= 2 else { return Path() }

        var path = Path()
        path.move(to: pts[0])

        for i in 1..<pts.count {
            let p0 = pts[i - 1]
            let p1 = pts[i]
            let midX = (p0.x + p1.x) / 2
            path.addCurve(to: p1, control1: CGPoint(x: midX, y: p0.y), control2: CGPoint(x: midX, y: p1.y))
        }

        return path
    }

    private func areaPath(width: CGFloat, height: CGFloat) -> Path {
        var path = linePath(width: width, height: height)
        guard !path.isEmpty else { return path }
        path.addLine(to: CGPoint(x: width, y: height))
        path.addLine(to: CGPoint(x: 0, y: height))
        path.closeSubpath()
        return path
    }
}

// MARK: - 2. Concentric Activity Rings (Apple Activity / Radial chart inspired)

/// Concentric circular activity rings displaying multiple simultaneous metrics
/// (e.g., Performance Cores, Efficiency Cores, Neural Engine / GPU).
public struct ConcentricActivityRings: View {
    public struct Ring: Identifiable, Sendable {
        public let id: String
        public let value: Double // 0.0 ... 1.0
        public let color: Color
        public let label: String

        public init(id: String, value: Double, color: Color, label: String) {
            self.id = id
            self.value = value
            self.color = color
            self.label = label
        }
    }

    public let rings: [Ring]
    public let centerLabel: String?
    public let centerValue: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(rings: [Ring], centerLabel: String? = nil, centerValue: String? = nil) {
        self.rings = rings
        self.centerLabel = centerLabel
        self.centerValue = centerValue
    }

    public var body: some View {
        ZStack {
            ForEach(Array(rings.enumerated()), id: \.element.id) { index, ring in
                let inset = CGFloat(index) * 12.0
                ringTrack(inset: inset, color: ring.color.opacity(0.15))
                ringProgress(value: ring.value, inset: inset, color: ring.color)
                    .animation(reduceMotion ? nil : UI.Motion.settle, value: ring.value)
            }

            if let val = centerValue {
                VStack(spacing: 1) {
                    Text(val)
                        .font(UI.cardTitleFont.monospacedDigit())
                        .foregroundStyle(UI.textPrimary)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: val)
                    if let lbl = centerLabel {
                        Text(lbl)
                            .font(UI.captionFont.monospacedDigit())
                            .foregroundStyle(UI.textTertiary)
                    }
                }
            }
        }
        .frame(width: 80, height: 80)
    }

    private func ringTrack(inset: CGFloat, color: Color) -> some View {
        Circle()
            .stroke(color, lineWidth: 6)
            .padding(inset)
    }

    private func ringProgress(value: Double, inset: CGFloat, color: Color) -> some View {
        Circle()
            .trim(from: 0, to: CGFloat(min(1.0, max(0.0, value))))
            .stroke(
                AngularGradient(
                    gradient: Gradient(colors: [color.opacity(0.8), color]),
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 6, lineCap: .round)
            )
            .rotationEffect(.degrees(-90))
            .padding(inset)
    }
}

// MARK: - 3. Radial Semi-Arc Gauge (uipkge.dev Gauge inspired)

/// 240-degree semi-arc meter for memory pressure, power, and thermal loads.
public struct RadialSemiGauge: View {
    public let value: Double // 0.0 ... 1.0
    public let title: String
    public let formattedValue: String
    public let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(value: Double, title: String, formattedValue: String, tint: Color = UI.statsAccent) {
        self.value = value
        self.title = title
        self.formattedValue = formattedValue
        self.tint = tint
    }

    public var body: some View {
        VStack(spacing: 2) {
            ZStack {
                // Background track (240 degrees)
                Circle()
                    .trim(from: 0.166, to: 0.833)
                    .stroke(UI.surfaceRaised.opacity(0.6), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(90))

                // Progress Arc
                Circle()
                    .trim(from: 0.166, to: 0.166 + CGFloat(min(1.0, max(0.0, value))) * 0.667)
                    .stroke(
                        LinearGradient(
                            colors: [tint.opacity(0.8), tint],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round)
                    )
                    .rotationEffect(.degrees(90))
                    .animation(reduceMotion ? nil : UI.Motion.settle, value: value)

                // Centered Value
                VStack(spacing: 0) {
                    Text(formattedValue)
                        .font(UI.cardTitleFont.monospacedDigit())
                        .foregroundStyle(UI.textPrimary)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: formattedValue)
                    Text(title)
                        .font(UI.captionFont.monospacedDigit())
                        .foregroundStyle(UI.textTertiary)
                }
            }
            .frame(width: 68, height: 68)
        }
    }
}

// MARK: - 4. Micro-Sparkline (Inline Table Data Series)

/// Compact inline sparkline graph for table rows (e.g. per-process CPU activity).
public struct MicroSparkline: View {
    public let values: [Double]
    public let tint: Color
    private let width: CGFloat

    public init(values: [Double], tint: Color = UI.statsAccent, width: CGFloat = 44) {
        self.values = values
        self.tint = tint
        self.width = width
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            if values.count >= 2 {
                let maxVal = max(0.01, values.max() ?? 1.0)
                let step = w / CGFloat(values.count - 1)

                Path { p in
                    for (index, val) in values.enumerated() {
                        let clamped = min(1.0, max(0.0, val / maxVal))
                        let pt = CGPoint(x: CGFloat(index) * step, y: h * CGFloat(1.0 - clamped))
                        if index == 0 {
                            p.move(to: pt)
                        } else {
                            p.addLine(to: pt)
                        }
                    }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))

                // Current point
                if let last = values.last {
                    let clamped = min(1.0, max(0.0, last / maxVal))
                    Circle()
                        .fill(tint)
                        .frame(width: 3, height: 3)
                        .position(x: w, y: h * CGFloat(1.0 - clamped))
                }
            }
        }
        .frame(width: width, height: 16)
    }
}

// MARK: - 5. Segmented Proportional Glass Bar

/// Segmented horizontal bar showing resource breakdown (e.g. App storage composition).
public struct SegmentedDistributionBar: View {
    public struct Segment: Identifiable, Sendable {
        public let id: String
        public let value: Double
        public let color: Color
        public let label: String

        public init(id: String, value: Double, color: Color, label: String) {
            self.id = id
            self.value = value
            self.color = color
            self.label = label
        }
    }

    public let segments: [Segment]
    public let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(segments: [Segment], height: CGFloat = 8) {
        self.segments = segments
        self.height = height
    }

    public var body: some View {
        let total = max(0.001, segments.reduce(0) { $0 + $1.value })

        GeometryReader { geo in
            HStack(spacing: 1.5) {
                ForEach(segments) { seg in
                    let fraction = max(0, seg.value / total)
                    let w = max(2, geo.size.width * CGFloat(fraction))
                    Rectangle()
                        .fill(seg.color)
                        .frame(width: w)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
            .animation(reduceMotion ? nil : UI.Motion.standard, value: segments.map(\.value))
        }
        .frame(height: height)
    }
}

// MARK: - 6. Weekly 7-Day Activity Bar Chart

/// Weekly bar chart displaying activity distribution (e.g. rewrites per day on Dashboard).
public struct WeeklyActivityBarChart: View {
    public struct DayActivity: Identifiable, Sendable {
        public let id: Date
        public let dayLabel: String
        public let count: Int
        public let isToday: Bool

        public init(day: Date, dayLabel: String, count: Int, isToday: Bool = false) {
            self.id = day
            self.dayLabel = dayLabel
            self.count = count
            self.isToday = isToday
        }
    }

    public let days: [DayActivity]
    public let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(days: [DayActivity], tint: Color = UI.writingAccent) {
        self.days = days
        self.tint = tint
    }

    public var body: some View {
        let maxCount = max(1, days.map(\.count).max() ?? 1)

        HStack(alignment: .bottom, spacing: 8) {
            ForEach(days) { day in
                VStack(spacing: 4) {
                    ZStack(alignment: .bottom) {
                        Capsule()
                            .fill(UI.surfaceRaised.opacity(0.4))
                            .frame(width: 8, height: 42)

                        let barH = max(4, CGFloat(day.count) / CGFloat(maxCount) * 42.0)
                        Capsule()
                            .fill(day.isToday ? tint : tint.opacity(0.65))
                            .frame(width: 8, height: barH)
                            .animation(reduceMotion ? nil : UI.Motion.settle, value: day.count)
                    }

                    Text(day.dayLabel)
                        .font(UI.captionFont.weight(day.isToday ? .semibold : .medium))
                        .foregroundStyle(day.isToday ? UI.textPrimary : UI.textTertiary)
                }
                .contentShape(Rectangle())
                .actionTooltip("\(day.dayLabel): \(day.count) \(day.count == 1 ? "action" : "actions")", hoverId: "weekly.bar.\(day.id)")
            }
        }
    }
}

// MARK: - 7. Glassy Donut / Ring Chart (uipkge.dev Donut / Radial inspired)

/// Translucent donut chart with multi-slice angle math, center summary, and specular bevels.
public struct GlassyDonutChart: View {
    public struct Slice: Identifiable, Sendable {
        public let id: String
        public let value: Double
        public let color: Color
        public let label: String

        public init(id: String, value: Double, color: Color, label: String) {
            self.id = id
            self.value = value
            self.color = color
            self.label = label
        }
    }

    public let slices: [Slice]
    public let centerValue: String?
    public let centerLabel: String?
    public let strokeWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        slices: [Slice],
        centerValue: String? = nil,
        centerLabel: String? = nil,
        strokeWidth: CGFloat = 18
    ) {
        self.slices = slices
        self.centerValue = centerValue
        self.centerLabel = centerLabel
        self.strokeWidth = strokeWidth
    }

    public var body: some View {
        let total = max(0.001, slices.reduce(0) { $0 + $1.value })

        ZStack {
            // Background subtle track
            Circle()
                .stroke(UI.surfaceRaised.opacity(0.3), lineWidth: strokeWidth)

            // Slices
            ForEach(computedSlices(total: total)) { item in
                Circle()
                    .trim(from: item.startTrim, to: item.endTrim)
                    .stroke(
                        LinearGradient(
                            colors: [item.color.opacity(0.85), item.color],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
            }

            // Centered Summary
            if let val = centerValue {
                VStack(spacing: 2) {
                    Text(val)
                        .font(UI.cardTitleFont.monospacedDigit())
                        .foregroundStyle(UI.textPrimary)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : UI.Motion.quick, value: val)
                    if let lbl = centerLabel {
                        Text(lbl)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(UI.textTertiary)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : UI.Motion.settle, value: slices.map(\.value))
        .padding(strokeWidth / 2)
    }

    private struct ComputedSlice: Identifiable {
        let id: String
        let color: Color
        let startTrim: CGFloat
        let endTrim: CGFloat
    }

    private func computedSlices(total: Double) -> [ComputedSlice] {
        var result: [ComputedSlice] = []
        var current: Double = 0
        let spacing: Double = slices.count > 1 ? 0.006 : 0.0

        for slice in slices {
            guard slice.value > 0 else { continue }
            let fraction = slice.value / total
            let start = current + spacing / 2.0
            let end = current + fraction - spacing / 2.0
            if end > start {
                result.append(ComputedSlice(
                    id: slice.id,
                    color: slice.color,
                    startTrim: CGFloat(start),
                    endTrim: CGFloat(end)
                ))
            }
            current += fraction
        }
        return result
    }
}
