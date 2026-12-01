import SwiftUI
import CoolDownKit

struct FanCurveEditorView: View {
    @EnvironmentObject private var model: ProAppModel
    @EnvironmentObject private var settings: SettingsStore

    @State private var draggingID: UUID?
    @State private var selectedID: UUID?
    @State private var isChoosingPreset = false

    private let tempRange: ClosedRange<Double> = 30...100
    private let fanRange: ClosedRange<Double> = 0...1

    var body: some View {
        TelemetryContent(updates: model.telemetryUpdates) { editorContent }
    }

    private var editorContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PanelFootnote(modeHint)

                PanelCard {
                    curveCanvas
                        .frame(maxWidth: .infinity)
                        .frame(height: 220)
                        .opacity(settings.settings.mode == .smartCurve ? 1 : 0.5)
                }

                if settings.settings.mode == .smartCurve {
                    selectedPointSummary
                    if isChoosingPreset {
                        presetChoices
                    } else {
                        editorButtons
                    }
                }

                PanelCard { statusRow }
                behaviorSettings
            }
        }
    }

    /// Presets replace the curve, so they take a second, deliberate click. The
    /// choice stays inside the panel because a dialog would close it.
    private var presetChoices: some View {
        PanelSection("Replace the curve with", icon: "chart.xyaxis.line") {
            Button("Default (Balanced)") {
                settings.resetCurveToDefault()
                finishChoosingPreset()
            }
            Button("Intel Anti-Throttle (Aggressive Cooling)") {
                settings.applyCurveProfile(.intelAntiThrottle)
                finishChoosingPreset()
            }
            Button("Cancel") { isChoosingPreset = false }
        }
        .liquidGlassButtonStyle(prominent: false)
    }

    private func finishChoosingPreset() {
        selectedID = nil
        isChoosingPreset = false
    }

    private var behaviorSettings: some View {
        PanelSection("Smart Curve behavior", icon: "slider.horizontal.3") {
            behaviorSlider(
                "Hysteresis", value: $settings.settings.curve.hysteresisC, in: 0.5...5, step: 0.5,
                text: String(format: "%.1f°C", settings.settings.curve.hysteresisC)
            )
            behaviorSlider(
                "Load boost max", value: $settings.settings.loadBoostMax, in: 0...0.4, step: 0.05,
                text: "\(Int(settings.settings.loadBoostMax * 100))%"
            )
            behaviorSlider(
                "Boost above load", value: $settings.settings.loadBoostThreshold, in: 20...95, step: 5,
                text: "\(Int(settings.settings.loadBoostThreshold))%"
            )
        }
        .controlSize(.small)
    }

    private func behaviorSlider(
        _ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double, text: String
    ) -> some View {
        HStack {
            Text(title).frame(width: 122, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
            Text(text).monospacedDigit().frame(width: 50, alignment: .trailing)
        }
        .font(.body)
    }

    private var modeHint: String {
        switch settings.settings.mode {
        case .systemAuto:
            return model.fanControlUnavailableOnThisMac
                ? "Fan telemetry is unavailable for this Mac's controller, so manual control is disabled."
                : "macOS controls fans. Curve editing is disabled."
        case .smartCurve:
            return "Fans follow CPU/GPU temperature with up to \(Int(settings.settings.loadBoostMax * 100))% load boost. Fan speed never decreases as temperature rises."
        case .manual:
            return "Fixed fan speed, set with the slider above. Choose Smart Curve to edit the curve."
        }
    }

    private var statusRow: some View {
        HStack(spacing: 14) {
            labeled("Temp", SensorFormatting.temperature(model.controlTemperatureC))
            if settings.settings.mode == .systemAuto {
                // System Auto does not command a target; show measured fan duty instead of "Target 0%".
                labeled("Actual", SensorFormatting.percent(model.snapshot.fans.first?.percent ?? 0))
            } else {
                labeled(
                    "Target",
                    model.helperControlIsReady ? SensorFormatting.percent(model.targetFanPercent) : "—"
                )
            }
            labeled("Boost", SensorFormatting.percent(model.loadBoostPercent))
            labeled("Load", String(format: "%.0f%%", model.loadMonitor.cpuLoadPercent))
            if let fan = model.snapshot.fans.first {
                labeled("RPM", SensorFormatting.rpm(fan.currentRPM))
            } else {
                labeled("RPM", "—")
            }
            Spacer()
        }
        .font(.body.monospacedDigit())
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(CoolDownTheme.secondaryText)
            Text(value).fontWeight(.semibold)
        }
    }

    private var editorButtons: some View {
        HStack {
            Button("Add Point") { addPoint() }
                .disabled(settings.settings.mode != .smartCurve)
            Button("Remove Point") { removeSelected() }
                .disabled(
                    selectedID == nil
                        || settings.settings.curve.points.count <= 2
                        || settings.settings.mode != .smartCurve
                )
            Spacer()
            Button("Presets…") {
                isChoosingPreset = true
            }
        }
        .liquidGlassButtonStyle(prominent: false)
    }

    @ViewBuilder
    private var selectedPointSummary: some View {
        if let selectedPoint {
            PanelSection("Selected point", icon: "scope") {
                Stepper(
                    value: selectedTemperatureBinding,
                    in: selectedTemperatureRange,
                    step: 1
                ) {
                    LabeledContent(
                        "Temperature",
                        value: SensorFormatting.temperature(selectedPoint.temperatureC)
                    )
                }
                Stepper(value: selectedFanBinding, in: selectedFanRange, step: 0.05) {
                    LabeledContent(
                        "Fan speed",
                        value: SensorFormatting.percent(selectedPoint.fanPercent)
                    )
                }
            }
            .monospacedDigit()
        } else {
            PanelFootnote("Select or drag a point to adjust it. Double-click the chart to add one.")
        }
    }

    private var selectedPoint: CurvePoint? {
        guard let selectedID else { return nil }
        return settings.settings.curve.points.first { $0.id == selectedID }
    }

    private var sortedPoints: [CurvePoint] {
        settings.settings.curve.points.sorted { $0.temperatureC < $1.temperatureC }
    }

    private static let curveStroke = StrokeStyle(lineWidth: 2.5, lineJoin: .round)
    private static let dashedGuideStroke = StrokeStyle(lineWidth: 1, dash: [4, 3])

    private var selectedTemperatureRange: ClosedRange<Double> {
        let points = sortedPoints
        guard let selectedID,
              let index = points.firstIndex(where: { $0.id == selectedID }) else { return tempRange }
        let lower = index == 0 ? tempRange.lowerBound : points[index - 1].temperatureC + 1
        let upper = index == points.count - 1 ? tempRange.upperBound : points[index + 1].temperatureC - 1
        return min(lower, upper)...max(lower, upper)
    }

    private var selectedTemperatureBinding: Binding<Double> {
        Binding(
            get: { selectedPoint?.temperatureC ?? tempRange.lowerBound },
            set: { updateSelectedPoint(temperatureC: $0) }
        )
    }

    private var selectedFanBinding: Binding<Double> {
        Binding(
            get: { selectedPoint?.fanPercent ?? fanRange.lowerBound },
            set: { updateSelectedPoint(fanPercent: $0) }
        )
    }

    private var selectedFanRange: ClosedRange<Double> {
        guard let selectedID else { return fanRange }
        let points = sortedPoints
        guard let index = points.firstIndex(where: { $0.id == selectedID }) else { return fanRange }
        let lower = index == 0 ? fanRange.lowerBound : points[index - 1].fanPercent
        let upper = index == points.count - 1 ? fanRange.upperBound : points[index + 1].fanPercent
        return min(lower, upper)...max(lower, upper)
    }

    private var curveCanvas: some View {
        GeometryReader { geo in
            let pad: CGFloat = 16
            let plot = CGSize(
                width: max(0, geo.size.width - pad * 2),
                height: max(0, geo.size.height - pad * 2)
            )
            let points = sortedPoints

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.03))

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.primary.opacity(0.1), lineWidth: 1)

                Canvas { context, _ in
                    var grid = Path()
                    for i in 0...7 {
                        let x = pad + plot.width * CGFloat(i) / 7
                        grid.move(to: CGPoint(x: x, y: pad))
                        grid.addLine(to: CGPoint(x: x, y: pad + plot.height))
                        let y = pad + plot.height * CGFloat(i) / 7
                        grid.move(to: CGPoint(x: pad, y: y))
                        grid.addLine(to: CGPoint(x: pad + plot.width, y: y))
                    }
                    context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 1)

                    if points.count >= 2 {
                        var curve = Path()
                        for (index, point) in points.enumerated() {
                            let p = pointToView(point, origin: CGPoint(x: pad, y: pad), size: plot)
                            if index == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
                        }
                        context.stroke(
                            curve,
                            with: .color(CoolDownTheme.accent),
                            style: Self.curveStroke
                        )
                    }

                    if let temp = model.controlTemperatureC {
                        let x = pad + tempToX(temp, width: plot.width)
                        var v = Path()
                        v.move(to: CGPoint(x: x, y: pad))
                        v.addLine(to: CGPoint(x: x, y: pad + plot.height))
                        context.stroke(
                            v,
                            with: .color(CoolDownTheme.warning.opacity(0.85)),
                            style: Self.dashedGuideStroke
                        )
                    }

                    if settings.settings.mode != .systemAuto, model.helperControlIsReady {
                        let targetY = pad + fanToY(model.targetFanPercent, height: plot.height)
                        var h = Path()
                        h.move(to: CGPoint(x: pad, y: targetY))
                        h.addLine(to: CGPoint(x: pad + plot.width, y: targetY))
                        context.stroke(
                            h,
                            with: .color(CoolDownTheme.calm.opacity(0.9)),
                            style: Self.dashedGuideStroke
                        )
                    }

                    context.draw(
                        Text("30°C").font(.subheadline).foregroundColor(CoolDownTheme.secondaryText),
                        at: CGPoint(x: pad + 2, y: pad + plot.height - 14),
                        anchor: .topLeading
                    )
                    context.draw(
                        Text("100°C").font(.subheadline).foregroundColor(CoolDownTheme.secondaryText),
                        at: CGPoint(x: pad + plot.width - 36, y: pad + plot.height - 14),
                        anchor: .topLeading
                    )
                    context.draw(
                        Text("100%").font(.subheadline).foregroundColor(CoolDownTheme.secondaryText),
                        at: CGPoint(x: pad + 2, y: pad + 2),
                        anchor: .topLeading
                    )
                }

                ForEach(settings.settings.curve.points) { point in
                    let pos = pointToView(point, origin: CGPoint(x: pad, y: pad), size: plot)
                    Circle()
                        .fill(selectedID == point.id ? CoolDownTheme.warning : CoolDownTheme.accent)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .scaleEffect(selectedID == point.id ? 1.25 : 1)
                        .position(pos)
                        .onTapGesture { selectedID = point.id }
                        .accessibilityLabel(
                            "Curve point, \(SensorFormatting.temperature(point.temperatureC)), \(SensorFormatting.percent(point.fanPercent))"
                        )
                        .accessibilityAddTraits(.isButton)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(pad: pad, plot: plot))
            .simultaneousGesture(
                SpatialTapGesture(count: 2)
                    .onEnded { event in
                        guard settings.settings.mode == .smartCurve else { return }
                        let local = CGPoint(x: event.location.x - pad, y: event.location.y - pad)
                        addPoint(at: local, canvas: plot)
                    }
            )
        }
        .padding(4)
    }

    private func dragGesture(pad: CGFloat, plot: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard settings.settings.mode == .smartCurve else { return }
                let location = CGPoint(x: value.location.x - pad, y: value.location.y - pad)
                if draggingID == nil {
                    let start = CGPoint(x: value.startLocation.x - pad, y: value.startLocation.y - pad)
                    draggingID = nearestPoint(to: start, in: plot)
                    selectedID = draggingID
                }
                if let id = draggingID {
                    updatePoint(id: id, location: location, canvas: plot)
                }
            }
            .onEnded { _ in
                draggingID = nil
            }
    }

    private func nearestPoint(to location: CGPoint, in plot: CGSize) -> UUID? {
        let points = settings.settings.curve.points
        var best: (UUID, CGFloat)?
        for point in points {
            let p = pointToView(point, origin: .zero, size: plot)
            let dist = hypot(p.x - location.x, p.y - location.y)
            if dist < 24, best.map({ dist < $0.1 }) ?? true {
                best = (point.id, dist)
            }
        }
        return best?.0
    }

    private func pointToView(_ point: CurvePoint, origin: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: origin.x + tempToX(point.temperatureC, width: size.width),
            y: origin.y + fanToY(point.fanPercent, height: size.height)
        )
    }

    private func tempToX(_ temp: Double, width: CGFloat) -> CGFloat {
        let t = ((temp - tempRange.lowerBound) / (tempRange.upperBound - tempRange.lowerBound)).clamped(to: 0...1)
        return CGFloat(t) * width
    }

    private func fanToY(_ fan: Double, height: CGFloat) -> CGFloat {
        CGFloat(1 - fan.clamped(to: fanRange)) * height
    }

    private func viewToTemp(_ x: CGFloat, width: CGFloat) -> Double {
        let t = Double(x / max(width, 1)).clamped(to: 0...1)
        return tempRange.lowerBound + (tempRange.upperBound - tempRange.lowerBound) * t
    }

    private func viewToFan(_ y: CGFloat, height: CGFloat) -> Double {
        (1 - Double(y / max(height, 1))).clamped(to: fanRange)
    }

    private func updatePoint(id: UUID, location: CGPoint, canvas: CGSize) {
        var points = settings.settings.curve.points.sorted { $0.temperatureC < $1.temperatureC }
        guard let sortedIndex = points.firstIndex(where: { $0.id == id }) else { return }

        let minTemp = sortedIndex == 0 ? tempRange.lowerBound : points[sortedIndex - 1].temperatureC + 1
        let maxTemp = sortedIndex == points.count - 1 ? tempRange.upperBound : points[sortedIndex + 1].temperatureC - 1
        var temp = viewToTemp(location.x, width: canvas.width)
        temp = min(max(temp, minTemp), max(minTemp, maxTemp))
        let lowerFan = sortedIndex == 0 ? fanRange.lowerBound : points[sortedIndex - 1].fanPercent
        let upperFan = sortedIndex == points.count - 1 ? fanRange.upperBound : points[sortedIndex + 1].fanPercent
        let fan = viewToFan(location.y, height: canvas.height)
            .clamped(to: min(lowerFan, upperFan)...max(lowerFan, upperFan))

        points[sortedIndex].temperatureC = temp
        points[sortedIndex].fanPercent = fan
        settings.settings.curve.points = points
    }

    private func updateSelectedPoint(temperatureC: Double? = nil, fanPercent: Double? = nil) {
        guard let selectedID else { return }
        var points = settings.settings.curve.points.sorted { $0.temperatureC < $1.temperatureC }
        guard let index = points.firstIndex(where: { $0.id == selectedID }) else { return }
        if let temperatureC {
            points[index].temperatureC = temperatureC.clamped(to: selectedTemperatureRange)
        }
        if let fanPercent {
            points[index].fanPercent = fanPercent.clamped(to: selectedFanRange)
        }
        settings.settings.curve.points = points.sorted { $0.temperatureC < $1.temperatureC }
    }

    private func addPoint() {
        let points = settings.settings.curve.points.sorted { $0.temperatureC < $1.temperatureC }
        guard points.count >= 2 else { return }

        let gaps = zip(points, points.dropFirst())
        guard let widest = gaps.max(by: {
            ($0.1.temperatureC - $0.0.temperatureC) < ($1.1.temperatureC - $1.0.temperatureC)
        }) else { return }
        let midTemp = (widest.0.temperatureC + widest.1.temperatureC) / 2
        guard canInsertPoint(at: midTemp) else { return }
        let midFan = settings.settings.curve.fanPercent(for: midTemp)
        let point = CurvePoint(temperatureC: midTemp, fanPercent: midFan)
        settings.settings.curve.points.append(point)
        settings.settings.curve.points.sort { $0.temperatureC < $1.temperatureC }
        selectedID = point.id
    }

    private func addPoint(at location: CGPoint, canvas: CGSize) {
        let temp = viewToTemp(location.x, width: canvas.width)
        guard canInsertPoint(at: temp) else { return }
        let points = settings.settings.curve.points.sorted { $0.temperatureC < $1.temperatureC }
        let lowerFan = points.last(where: { $0.temperatureC < temp })?.fanPercent ?? fanRange.lowerBound
        let upperFan = points.first(where: { $0.temperatureC > temp })?.fanPercent ?? fanRange.upperBound
        let fan = viewToFan(location.y, height: canvas.height)
            .clamped(to: min(lowerFan, upperFan)...max(lowerFan, upperFan))
        let point = CurvePoint(temperatureC: temp, fanPercent: fan)
        settings.settings.curve.points.append(point)
        settings.settings.curve.points.sort { $0.temperatureC < $1.temperatureC }
        selectedID = point.id
    }

    private func canInsertPoint(at temperatureC: Double) -> Bool {
        !settings.settings.curve.points.contains { abs($0.temperatureC - temperatureC) < 1 }
    }

    private func removeSelected() {
        guard let selectedID else { return }
        guard settings.settings.curve.points.count > 2 else { return }
        settings.settings.curve.points.removeAll { $0.id == selectedID }
        self.selectedID = nil
    }
}
