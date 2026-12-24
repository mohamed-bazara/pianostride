import Charts
import SwiftUI

/// Practice time as a bar: days (last 4 weeks) or weeks (last 12).
struct PracticeTimeCard: View {
    enum Span: String { case days, weeks }
    var data: DashboardData
    @State private var span: Span = .days

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Practice time").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                    Text(subtitle).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).monospacedDigit()
                }
                Spacer()
                ChoiceBar(options: [(Span.days, "Days"), (Span.weeks, "Weeks")], selection: $span, compact: true)
                    .frame(width: 170)
            }
            if !data.hasPractice {
                EmptyChartNote(text: "No practice time yet – after your first session, your active minutes per day appear here.")
                    .frame(height: 180)
            } else if span == .days {
                Chart(data.days) { d in
                    BarMark(x: .value("Day", d.date, unit: .day), y: .value("Minutes", d.minutes))
                        .foregroundStyle(Theme.Palette.brand.gradient)
                        .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)") } } }
                .chartYAxisLabel("min")
                .frame(height: 180)
                .accessibilityLabel("Practice minutes over the last 28 days")
            } else {
                Chart(data.weeks) { w in
                    BarMark(x: .value("Week", w.start, unit: .weekOfYear), y: .value("Minutes", w.minutes))
                        .foregroundStyle(Theme.Palette.brand.gradient)
                        .cornerRadius(3)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)") } } }
                .chartYAxisLabel("min")
                .frame(height: 180)
                .accessibilityLabel("Practice minutes over the last 12 weeks")
            }
        }
        .card()
    }

    private var subtitle: String {
        if span == .days {
            let active = data.days.filter { $0.minutes > 0 }.count
            return "\(Int(data.totalMinutes28.rounded())) min active in 4 weeks · on \(active) days"
        }
        let avg = data.weeks.isEmpty ? 0 : data.weeks.reduce(0) { $0 + $1.minutes } / Double(data.weeks.count)
        return "Avg. \(Int(avg.rounded())) min per week · this week \(Int(data.minutesThisWeek.rounded())) min"
    }
}

/// Skills radar (six axes, 0–100%).
struct SkillRadarCard: View {
    var data: DashboardData

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Text("Skills").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
                InfoTip(text: "In each area, recent results count more than older ones.")
            }
            SkillRadar(skills: data.skills)
                .frame(height: 260)
                .frame(maxWidth: .infinity)
        }
        .card()
    }
}

struct SkillRadar: View {
    var skills: [DashboardData.SkillValue]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { ctx, size in
            let n = skills.count
            guard n >= 3 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width / 2 - 70, size.height / 2 - 42)
            func point(_ i: Int, _ r: CGFloat) -> CGPoint {
                let angle = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(n)
                return CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            }
            for ring in [0.25, 0.5, 0.75, 1.0] {
                var p = Path()
                for i in 0..<n { i == 0 ? p.move(to: point(i, radius * ring)) : p.addLine(to: point(i, radius * ring)) }
                p.closeSubpath()
                ctx.stroke(p, with: .color(ring == 1 ? Theme.Palette.lineStrong : Theme.Palette.line), lineWidth: 1)
            }
            for i in 0..<n {
                var axis = Path()
                axis.move(to: center)
                axis.addLine(to: point(i, radius))
                ctx.stroke(axis, with: .color(Theme.Palette.line), lineWidth: 1)
            }
            var shape = Path()
            for (i, s) in skills.enumerated() {
                let p = point(i, radius * CGFloat(max(0.03, s.value ?? 0)))
                i == 0 ? shape.move(to: p) : shape.addLine(to: p)
            }
            shape.closeSubpath()
            ctx.fill(shape, with: .color(Theme.Palette.brandSoft))
            ctx.stroke(shape, with: .color(Theme.Palette.brand), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            for (i, s) in skills.enumerated() {
                if let v = s.value {
                    let p = point(i, radius * CGFloat(v))
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(Theme.Palette.brand))
                }
                let labelPoint = point(i, radius + 26)
                let value = s.value.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"
                ctx.draw(Text(s.area.title).font(Theme.Typo.small.weight(.semibold)).foregroundStyle(Theme.Palette.ink), at: CGPoint(x: labelPoint.x, y: labelPoint.y - 7))
                ctx.draw(Text(value).font(Theme.Typo.small.monospacedDigit()).foregroundStyle(Theme.Palette.inkSoft),
                         at: CGPoint(x: labelPoint.x, y: labelPoint.y + 8))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Skills")
        .accessibilityValue(skills.map { "\($0.area.title) \($0.value.map { "\(Int($0 * 100)) percent" } ?? "no data")" }
            .joined(separator: ", "))
    }
}

/// Development by ability over the weeks (lines).
struct SkillTrendCard: View {
    var data: DashboardData

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Development").font(Theme.Typo.heading).foregroundStyle(Theme.Palette.ink)
            Text("Accuracy per Week").font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft)
            if data.skillHistory.isEmpty {
                EmptyChartNote(text: "Once you have practiced for a few weeks, you will see here how each area develops.")
                    .frame(height: 250)
            } else {
                Chart(data.skillHistory) { p in
                    LineMark(x: .value("Week", p.week, unit: .weekOfYear), y: .value("Accuracy", p.accuracy * 100))
                        .foregroundStyle(by: .value("Area", p.area.title))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: SkillTrendCard.dash(for: p.area)))
                    PointMark(x: .value("Week", p.week, unit: .weekOfYear), y: .value("Accuracy", p.accuracy * 100))
                        .foregroundStyle(by: .value("Area", p.area.title))
                        .symbolSize(14)
                }
                .chartForegroundStyleScale(domain: DashboardData.SkillArea.allCases.map(\.title),
                                           range: DashboardData.SkillArea.allCases.map(SkillTrendCard.color(for:)))
                .chartYScale(domain: 0...100)
                .chartYAxis { AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { v in
                    AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .weekOfYear, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 250)
                .accessibilityLabel("Development of your skills over the weeks")
                SkillTrendLegend()
            }
        }
        .card()
    }

    /// Three pallet colors (Petrol, Ink, Gray), each applied in solid and striped patterns - instead of six
    /// similar foreign colors.
    static func color(for area: DashboardData.SkillArea) -> Color {
        switch area {
        case .reading, .chords: return Theme.Palette.brand
        case .rhythm, .technique: return Theme.Palette.ink
        case .ear, .repertoire: return Theme.Palette.heard
        }
    }

    static func dash(for area: DashboardData.SkillArea) -> [CGFloat] {
        switch area {
        case .reading, .rhythm, .ear: return []
        case .chords, .technique, .repertoire: return [5, 4]
        }
    }
}

/// Development legend: line pattern and name in readable size (instead of the small standard legend).
private struct SkillTrendLegend: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: Theme.Space.xs) {
            ForEach(DashboardData.SkillArea.allCases) { area in
                HStack(spacing: 6) {
                    Path { p in p.move(to: CGPoint(x: 0, y: 1)); p.addLine(to: CGPoint(x: 22, y: 1)) }
                        .stroke(SkillTrendCard.color(for: area),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: SkillTrendCard.dash(for: area)))
                        .frame(width: 22, height: 2)
                    Text(area.title).font(Theme.Typo.small).foregroundStyle(Theme.Palette.ink)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct EmptyChartNote: View {
    var text: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.smallCorner, style: .continuous)
                .fill(Theme.Palette.fill)
            VStack(spacing: Theme.Space.s) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 20)).foregroundStyle(Theme.Palette.inkFaint)
                Text(text).font(Theme.Typo.meta).foregroundStyle(Theme.Palette.inkSoft).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
            .padding()
        }
    }
}
