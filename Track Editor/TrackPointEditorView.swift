//
//  TrackPointEditorView.swift
//  Track Editor
//

import SwiftUI
import TrackCore

struct TrackPointEditorView: View {
    let model: TrackDocumentModel
    let targets: [EditableSeriesTarget]
    let entries: [EditablePointEntry]
    let segmentBreaks: [Int]
    let spikes: [DetectedSpike]
    let availableMetrics: [TelemetryMetric]
    let unitPreference: UnitPreference

    @Binding var activeTarget: EditableSeriesTarget?
    @Binding var selectedMetric: TelemetryMetric
    @Binding var playheadIndex: Int
    @Binding var selectedRange: ClosedRange<Int>?
    @Binding var followPlayhead: Bool

    let onDeleteCurrentPoint: () -> Void
    let onKeepRange: (ClosedRange<Int>) -> Void
    let onCutRange: (ClosedRange<Int>, CutRangeMode) -> Void
    let onChangeMetricValue: (Int, TelemetryMetric, Double) -> Void
    let onMergeAdjacentSegments: (Int) -> Void
    let onMergeAllSegments: () -> Void
    let onSplitAtCurrentPoint: () -> Void
    let onCombineFiles: () -> Void
    let onJumpToPreviousSpike: () -> Void
    let onJumpToNextSpike: () -> Void
    var onDropTrackFiles: (([TrackDocumentModel], TrackInsertPosition) -> Void)? = nil
    var onDropError: ((String) -> Void)? = nil

    @State private var activeDragTarget: ScrubberDragTarget?
    @State private var metricDrag: MetricDragState?

    private enum ScrubberDragTarget {
        case startHandle
        case endHandle
        case pendingPlot(pointIndex: Int, yLow: Double, yHigh: Double, startedNearValueKnob: Bool)
        case playhead
        case adjustMetric(pointIndex: Int, yLow: Double, yHigh: Double)
    }

    private struct MetricDragState: Equatable {
        let pointIndex: Int
        let frozenYLow: Double
        let frozenYHigh: Double
        var currentRawValue: Double
        var currentDisplayValue: Double
        var currentY: CGFloat
    }

    private struct PlotMetrics {
        let useMetric: Bool
        let displayValues: [Double?]
        let yLow: Double
        let yHigh: Double
        let minRaw: Double?
        let maxRaw: Double?

        var yRange: Double { max(yHigh - yLow, 0.001) }
    }

    private var clampedPlayhead: Int {
        guard !entries.isEmpty else { return 0 }
        return max(0, min(playheadIndex, entries.count - 1))
    }

    private var activeEntry: EditablePointEntry? {
        guard !entries.isEmpty else { return nil }
        return entries[clampedPlayhead]
    }

    private var activeSpike: DetectedSpike? {
        spikes.first { $0.flatIndex == clampedPlayhead }
    }

    private var spikeIndexSet: Set<Int> {
        Set(spikes.map(\.flatIndex))
    }

    private var trackBreaks: [Int] {
        TrackEditorEngine.trackBreakIndices(in: entries)
    }

    private var trackBreakSet: Set<Int> {
        Set(trackBreaks)
    }

    private var orderedTrackIndices: [Int] {
        var seen: [Int] = []
        for entry in entries where seen.last != entry.trackIndex {
            if !seen.contains(entry.trackIndex) {
                seen.append(entry.trackIndex)
            }
        }
        return seen
    }

    private func displayTrackNumber(for trackIndex: Int) -> Int {
        if let pos = orderedTrackIndices.firstIndex(of: trackIndex) {
            return pos + 1
        }
        return trackIndex + 1
    }

    private var accentColor: Color {
        guard !availableMetrics.isEmpty else { return .accentColor }
        return color(for: selectedMetric)
    }

    private func color(for metric: TelemetryMetric) -> Color {
        switch metric {
        case .elevation: return .teal
        case .speed: return .blue
        case .heartRate: return .red
        case .cadence: return .purple
        case .power: return .orange
        case .temperature: return .cyan
        @unknown default: return .accentColor
        }
    }

    private func metricRawValue(for metric: TelemetryMetric, in entry: EditablePointEntry) -> Double? {
        switch metric {
        case .speed:
            return entry.point.speed ?? entry.impliedSpeedFromPrevious
        default:
            return metric.rawValue(from: entry.point)
        }
    }

    private var nearestSegmentMergeIndex: Int? {
        guard !segmentBreaks.isEmpty else { return nil }
        var bestBreakOffset = 0
        var bestDist = Int.max
        for (offset, breakIdx) in segmentBreaks.enumerated() {
            let d = abs(breakIdx - clampedPlayhead)
            if d < bestDist {
                bestDist = d
                bestBreakOffset = offset
            }
        }
        return bestBreakOffset + 1 // 1-based secondSegmentIndex
    }

    private func computePlotMetrics() -> PlotMetrics {
        let useMetric = !availableMetrics.isEmpty
        var values: [Double?] = []
        values.reserveCapacity(entries.count)
        var rawValidValues: [Double] = []
        rawValidValues.reserveCapacity(entries.count)

        if useMetric {
            for entry in entries {
                if let drag = metricDrag, drag.pointIndex == entry.flatIndex {
                    rawValidValues.append(drag.currentRawValue)
                    values.append(drag.currentDisplayValue)
                } else if let raw = metricRawValue(for: selectedMetric, in: entry), raw.isFinite {
                    rawValidValues.append(raw)
                    values.append(selectedMetric.displayValue(from: raw, units: unitPreference))
                } else {
                    values.append(nil)
                }
            }
        } else {
            for entry in entries {
                let step = entry.stepDistanceFromPrevious ?? 0
                rawValidValues.append(step)
                values.append(step)
            }
        }

        if let drag = metricDrag {
            return PlotMetrics(
                useMetric: useMetric,
                displayValues: values,
                yLow: drag.frozenYLow,
                yHigh: drag.frozenYHigh,
                minRaw: rawValidValues.min(),
                maxRaw: rawValidValues.max()
            )
        }

        let validValues = values.compactMap { $0 }
        let rawMin = validValues.min() ?? 0
        let rawMax = validValues.max() ?? 1
        let span = max(rawMax - rawMin, 0.001)
        let yLow = useMetric ? (rawMin - span * 0.08) : 0
        let yHigh = rawMax + span * 0.08
        return PlotMetrics(
            useMetric: useMetric,
            displayValues: values,
            yLow: yLow,
            yHigh: yHigh,
            minRaw: rawValidValues.min(),
            maxRaw: rawValidValues.max()
        )
    }

    private var canTrimRange: Bool {
        guard let range = selectedRange, entries.count > 1 else { return false }
        return !(range.lowerBound == 0 && range.upperBound == entries.count - 1)
    }

    private var canCutRange: Bool {
        guard let range = selectedRange, !entries.isEmpty else { return false }
        // Prevent deleting every single point in the track/route
        let remaining = entries.count - (range.upperBound - range.lowerBound + 1)
        return remaining >= 1
    }

    private var canSplitAtPlayhead: Bool {
        entries.count >= 3 && clampedPlayhead >= 1 && clampedPlayhead <= entries.count - 2
    }

    var body: some View {
        VStack(spacing: 7) {
            headerBar
            statusStrip
            scrubberTimeline
            actionFooter
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .timelineFileDrop(
            onDropModels: onDropTrackFiles,
            onDropError: onDropError
        )
        .onChange(of: selectedMetric) { _, _ in
            metricDrag = nil
            activeDragTarget = nil
        }
    }

    // MARK: - Header Bar (Metric Switcher + Point Step / Delete)

    private var headerBar: some View {
        HStack(spacing: 10) {
            if targets.count > 1 {
                Menu {
                    ForEach(targets) { target in
                        Button {
                            activeTarget = target
                        } label: {
                            HStack {
                                Text(target.displayName(in: model))
                                if target == activeTarget {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(activeTarget?.displayName(in: model) ?? "Track", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .fixedSize()
            }

            if !availableMetrics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(availableMetrics.enumerated()), id: \.element.id) { index, metric in
                            let isSelected = (selectedMetric == metric)
                            let pillColor = color(for: metric)
                            Button {
                                selectedMetric = metric
                            } label: {
                                Label(metric.displayName, systemImage: metric.systemImage)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected
                                            ? AnyShapeStyle(pillColor.opacity(0.22))
                                            : AnyShapeStyle(Color.secondary.opacity(0.1)),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(isSelected ? pillColor.opacity(0.45) : Color.clear, lineWidth: 1)
                                    )
                                    .foregroundStyle(isSelected ? pillColor : .primary)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .help("\(metric.displayName) (Press \(index + 1), or M / ⇧M to cycle metrics)")
                        }
                    }
                }
            } else {
                Label("Point Timeline", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
            }

            // Step backward / forward / delete point
            HStack(spacing: 4) {
                Button {
                    stepPlayhead(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.semibold))
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(clampedPlayhead <= 0)
                .help("Previous Point (←) · ⇧← Step 10")

                Button {
                    stepPlayhead(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(clampedPlayhead >= entries.count - 1)
                .help("Next Point (→) · ⇧→ Step 10")

                Button(role: .destructive) {
                    onDeleteCurrentPoint()
                } label: {
                    Label("Delete Point", systemImage: "trash")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
                .fixedSize()
                .disabled(entries.count <= 1)
                .help("Delete Active Point (⌫)")
            }
        }
    }

    // MARK: - Status Strip (Active Point Readout + Range Summary / Hints)

    private var statusStrip: some View {
        HStack(spacing: 8) {
            if let entry = activeEntry {
                HStack(spacing: 7) {
                    Text("Point \(entry.flatIndex + 1) / \(entries.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())

                    if orderedTrackIndices.count > 1 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("Trk \(displayTrackNumber(for: entry.trackIndex))/\(orderedTrackIndices.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.indigo)
                    }

                    if !segmentBreaks.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("Seg \(entry.segmentIndex + 1)/\(segmentBreaks.count + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(TrackFormatter.distance(entry.cumulativeDistanceMeters, units: unitPreference))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    let liveRawVal: Double? = {
                        if let drag = metricDrag, drag.pointIndex == entry.flatIndex {
                            return drag.currentRawValue
                        }
                        return metricRawValue(for: selectedMetric, in: entry)
                    }()

                    if !availableMetrics.isEmpty, let rawVal = liveRawVal {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(selectedMetric.formattedValue(rawVal, units: unitPreference))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accentColor)
                    }

                    if let spike = activeSpike {
                        Label(spike.reason, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 8)

            if let range = selectedRange {
                let summary = TrackEditorEngine.rangeSummary(entries: entries, range: range)
                HStack(spacing: 6) {
                    Text("Range \(range.lowerBound + 1)–\(range.upperBound + 1)")
                        .fontWeight(.semibold)
                    Text("·")
                    Text("\(summary.pointCount) pts")
                    if summary.distanceMeters > 0 {
                        Text("·")
                        Text(TrackFormatter.distance(summary.distanceMeters, units: unitPreference))
                    }
                    if let dur = summary.durationSeconds, dur > 0 {
                        Text("·")
                        Text(TrackFormatter.compactDuration(dur))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .layoutPriority(-1)
            } else {
                #if os(macOS)
                Text("Drag points on map · Drag graph ↑↓ to edit · ←/→ step 1 · ⇧←/→ step 10 · ⌫ delete")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
                #else
                Text("Drag points on map · Drag graph ↑↓ to edit · Drag handles to trim")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
                #endif
            }
        }
    }

    // MARK: - Interactive 1:1 Scrubber & Trim Strip

    private var scrubberTimeline: some View {
        GeometryReader { geo in
            let handleWidth: CGFloat = 14
            let topPad: CGFloat = 14
            let bottomPad: CGFloat = 10
            let plotMinX = handleWidth
            let plotMaxX = max(handleWidth + 1, geo.size.width - handleWidth)
            let plotWidth = plotMaxX - plotMinX
            let plotHeight = max(10, geo.size.height - topPad - bottomPad)
            let count = entries.count
            let plot = computePlotMetrics()

            let xForIndex: (Int) -> CGFloat = { idx in
                guard count > 1 else { return plotMinX + plotWidth * 0.5 }
                let fraction = CGFloat(max(0, min(idx, count - 1))) / CGFloat(count - 1)
                return plotMinX + fraction * plotWidth
            }

            let indexForX: (CGFloat) -> Int = { x in
                guard count > 1 else { return 0 }
                let fraction = max(0, min(1, (x - plotMinX) / plotWidth))
                return Int((fraction * CGFloat(count - 1)).rounded())
            }

            let yForDisplayValue: (Double, Double, Double) -> CGFloat = { val, yLo, yHi in
                let yRange = max(yHi - yLo, 0.001)
                let normY = CGFloat((val - yLo) / yRange)
                return topPad + (1.0 - normY) * plotHeight
            }

            let displayValueForY: (CGFloat, Double, Double) -> Double = { y, yLo, yHi in
                let yRange = max(yHi - yLo, 0.001)
                let normY = 1.0 - Double((y - topPad) / plotHeight)
                return yLo + normY * yRange
            }

            let rangeStartIdx = selectedRange?.lowerBound ?? 0
            let rangeEndIdx = selectedRange?.upperBound ?? max(0, count - 1)
            let hasActiveRange = selectedRange != nil

            let leftHandleX = xForIndex(rangeStartIdx)
            let rightHandleX = xForIndex(rangeEndIdx)
            let playheadX = xForIndex(clampedPlayhead)

            let activeValueY: CGFloat? = {
                guard plot.useMetric, clampedPlayhead < plot.displayValues.count else { return nil }
                if let drag = metricDrag, drag.pointIndex == clampedPlayhead {
                    return max(6, min(geo.size.height - 6, drag.currentY))
                }
                guard let val = plot.displayValues[clampedPlayhead] else { return nil }
                return max(6, min(geo.size.height - 6, yForDisplayValue(val, plot.yLow, plot.yHigh)))
            }()

            ZStack(alignment: .topLeading) {
                // Background plot container
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.08))

                // Waveform / telemetry sparkline + segment breaks + spike ticks
                Canvas { context, size in
                    drawTimelineCanvas(
                        context: context,
                        size: size,
                        plotMinX: plotMinX,
                        plotWidth: plotWidth,
                        topPad: topPad,
                        bottomPad: bottomPad,
                        plot: plot
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))

                // Dimmed excluded regions when a trim/cut range is active
                if hasActiveRange {
                    let leftWidth = max(0, leftHandleX - plotMinX)
                    if leftWidth > 0 {
                        Rectangle()
                            .fill(Color.black.opacity(0.28))
                            .frame(width: leftHandleX, height: geo.size.height)
                            .clipShape(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 8,
                                    bottomLeadingRadius: 8,
                                    bottomTrailingRadius: 0,
                                    topTrailingRadius: 0
                                )
                            )
                    }

                    let rightStartX = rightHandleX
                    let rightWidth = max(0, geo.size.width - rightStartX)
                    if rightWidth > 0 {
                        Rectangle()
                            .fill(Color.black.opacity(0.28))
                            .frame(width: rightWidth, height: geo.size.height)
                            .offset(x: rightStartX)
                            .clipShape(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 0,
                                    bottomLeadingRadius: 0,
                                    bottomTrailingRadius: 8,
                                    topTrailingRadius: 8
                                )
                            )
                    }

                    // Active selection frame rails (top & bottom)
                    let spanWidth = max(2, rightHandleX - leftHandleX)
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: spanWidth, height: 2.5)
                        .offset(x: leftHandleX, y: 0)
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: spanWidth, height: 2.5)
                        .offset(x: leftHandleX, y: geo.size.height - 2.5)
                }

                // Horizontal dashed reference line while vertically dragging a metric value
                if let drag = metricDrag {
                    let guideY = max(6, min(geo.size.height - 6, drag.currentY))
                    Path { path in
                        path.move(to: CGPoint(x: plotMinX, y: guideY))
                        path.addLine(to: CGPoint(x: plotMaxX, y: guideY))
                    }
                    .stroke(accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }

                // Playhead line + top knob + draggable curve value dot
                if !entries.isEmpty {
                    let playheadColor: Color = spikeIndexSet.contains(clampedPlayhead) ? .orange : .primary
                    Rectangle()
                        .fill(playheadColor.opacity(0.85))
                        .frame(width: 2, height: geo.size.height)
                        .offset(x: playheadX - 1, y: 0)

                    Circle()
                        .fill(playheadColor)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .offset(x: playheadX - 5, y: 2)

                    if let knobY = activeValueY {
                        let isDraggingValue = (metricDrag != nil)
                        ZStack {
                            if isDraggingValue {
                                Circle()
                                    .fill(accentColor.opacity(0.28))
                                    .frame(width: 24, height: 24)
                            }
                            Circle()
                                .fill(accentColor)
                                .frame(width: isDraggingValue ? 12 : 9, height: isDraggingValue ? 12 : 9)
                                .overlay(Circle().stroke(Color.white, lineWidth: 1.8))
                                .shadow(color: .black.opacity(0.32), radius: 2.5, y: 1)
                        }
                        .position(x: playheadX, y: knobY)
                    }
                }

                // Floating value readout badge while dragging up/down on the graph
                if let drag = metricDrag {
                    let badgeX: CGFloat = (playheadX > geo.size.width * 0.72) ? (playheadX - 52) : (playheadX + 52)
                    let badgeY = max(16, min(geo.size.height - 16, drag.currentY))
                    Text(selectedMetric.formattedValue(drag.currentRawValue, units: unitPreference))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(accentColor.opacity(0.5), lineWidth: 1))
                        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                        .position(x: max(48, min(geo.size.width - 48, badgeX)), y: badgeY)
                }

                // Left trim handle (In)
                trimHandleView(isLeading: true, isActive: hasActiveRange)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: leftHandleX - handleWidth)

                // Right trim handle (Out)
                trimHandleView(isLeading: false, isActive: hasActiveRange)
                    .frame(width: handleWidth, height: geo.size.height)
                    .offset(x: rightHandleX)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard count > 0 else { return }
                        if activeDragTarget == nil {
                            let startX = value.startLocation.x
                            let startY = value.startLocation.y
                            let hitSlop: CGFloat = 18
                            let distLeft = abs(startX - (leftHandleX - handleWidth * 0.5))
                            let distRight = abs(startX - (rightHandleX + handleWidth * 0.5))

                            if distLeft <= hitSlop && distLeft <= distRight {
                                activeDragTarget = .startHandle
                            } else if distRight <= hitSlop {
                                activeDragTarget = .endHandle
                            } else {
                                let nearKnob: Bool
                                if let knobY = activeValueY {
                                    nearKnob = hypot(startX - playheadX, startY - knobY) <= 15
                                } else {
                                    nearKnob = false
                                }
                                let targetIdx = nearKnob ? clampedPlayhead : indexForX(startX)
                                playheadIndex = targetIdx
                                activeDragTarget = .pendingPlot(
                                    pointIndex: targetIdx,
                                    yLow: plot.yLow,
                                    yHigh: plot.yHigh,
                                    startedNearValueKnob: nearKnob
                                )
                            }
                        }

                        switch activeDragTarget {
                        case .startHandle:
                            let targetIdx = indexForX(value.location.x)
                            let currentEnd = selectedRange?.upperBound ?? max(0, count - 1)
                            let newStart = max(0, min(targetIdx, currentEnd))
                            selectedRange = newStart...currentEnd
                            playheadIndex = newStart

                        case .endHandle:
                            let targetIdx = indexForX(value.location.x)
                            let currentStart = selectedRange?.lowerBound ?? 0
                            let newEnd = max(currentStart, min(targetIdx, count - 1))
                            selectedRange = currentStart...newEnd
                            playheadIndex = newEnd

                        case .pendingPlot(let pointIndex, let yLow, let yHigh, let nearKnob):
                            let dx = abs(value.translation.width)
                            let dy = abs(value.translation.height)
                            let threshold: CGFloat = nearKnob ? 3.5 : 6.0
                            guard hypot(dx, dy) >= threshold else { return }

                            let isVertical = plot.useMetric && (nearKnob ? (dy >= dx * 0.75) : (dy > dx * 1.15))
                            if isVertical {
                                activeDragTarget = .adjustMetric(pointIndex: pointIndex, yLow: yLow, yHigh: yHigh)
                                updateMetricDrag(
                                    pointIndex: pointIndex,
                                    locationY: value.location.y,
                                    yLow: yLow,
                                    yHigh: yHigh,
                                    displayValueForY: displayValueForY,
                                    yForDisplayValue: yForDisplayValue
                                )
                            } else {
                                activeDragTarget = .playhead
                                playheadIndex = indexForX(value.location.x)
                            }

                        case .adjustMetric(let pointIndex, let yLow, let yHigh):
                            updateMetricDrag(
                                pointIndex: pointIndex,
                                locationY: value.location.y,
                                yLow: yLow,
                                yHigh: yHigh,
                                displayValueForY: displayValueForY,
                                yForDisplayValue: yForDisplayValue
                            )

                        case .playhead, .none:
                            playheadIndex = indexForX(value.location.x)
                        }
                    }
                    .onEnded { _ in
                        if case .adjustMetric(let pointIndex, _, _) = activeDragTarget,
                           let drag = metricDrag {
                            onChangeMetricValue(pointIndex, selectedMetric, drag.currentRawValue)
                        }
                        activeDragTarget = nil
                        metricDrag = nil
                    }
            )
        }
        .frame(height: 108)
    }

    private func updateMetricDrag(
        pointIndex: Int,
        locationY: CGFloat,
        yLow: Double,
        yHigh: Double,
        displayValueForY: (CGFloat, Double, Double) -> Double,
        yForDisplayValue: (Double, Double, Double) -> CGFloat
    ) {
        let unclampedDisplay = displayValueForY(locationY, yLow, yHigh)
        let rawVal = selectedMetric.rawValue(fromDisplayValue: unclampedDisplay, units: unitPreference)
        let effectiveDisplay = selectedMetric.displayValue(from: rawVal, units: unitPreference)
        let clampedY = yForDisplayValue(effectiveDisplay, yLow, yHigh)

        metricDrag = MetricDragState(
            pointIndex: pointIndex,
            frozenYLow: yLow,
            frozenYHigh: yHigh,
            currentRawValue: rawVal,
            currentDisplayValue: effectiveDisplay,
            currentY: clampedY
        )
    }

    private func trimHandleView(isLeading: Bool, isActive: Bool) -> some View {
        ZStack {
            UnevenRoundedRectangle(
                topLeadingRadius: isLeading ? 7 : 1,
                bottomLeadingRadius: isLeading ? 7 : 1,
                bottomTrailingRadius: isLeading ? 1 : 7,
                topTrailingRadius: isLeading ? 1 : 7
            )
            .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.32))

            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(isActive ? 0.92 : 0.75))
                .frame(width: 2.5, height: 22)
        }
    }

    private func drawTimelineCanvas(
        context: GraphicsContext,
        size: CGSize,
        plotMinX: CGFloat,
        plotWidth: CGFloat,
        topPad: CGFloat,
        bottomPad: CGFloat,
        plot: PlotMetrics
    ) {
        let count = entries.count
        guard count > 0, plotWidth > 2 else { return }

        let plotHeight = max(10, size.height - topPad - bottomPad)

        // Subtle horizontal guide lines
        for step in 1...2 {
            let y = topPad + plotHeight * CGFloat(step) / 3.0
            var gridPath = Path()
            gridPath.move(to: CGPoint(x: plotMinX, y: y))
            gridPath.addLine(to: CGPoint(x: plotMinX + plotWidth, y: y))
            context.stroke(gridPath, with: .color(.secondary.opacity(0.14)), lineWidth: 0.75)
        }

        // Track & segment break vertical dividers
        if count > 1 {
            let trackSet = trackBreakSet
            for breakIdx in segmentBreaks {
                let x = plotMinX + (CGFloat(breakIdx) / CGFloat(count - 1)) * plotWidth
                let isTrackBreak = trackSet.contains(breakIdx)
                var breakPath = Path()
                breakPath.move(to: CGPoint(x: x, y: 4))
                breakPath.addLine(to: CGPoint(x: x, y: size.height - 4))
                context.stroke(
                    breakPath,
                    with: .color(isTrackBreak ? .indigo.opacity(0.8) : .purple.opacity(0.65)),
                    style: StrokeStyle(lineWidth: isTrackBreak ? 1.8 : 1.4, dash: isTrackBreak ? [5, 3] : [4, 3])
                )

                if isTrackBreak, entries.indices.contains(breakIdx) {
                    let trkNum = displayTrackNumber(for: entries[breakIdx].trackIndex)
                    let badge = Text("T\(trkNum)")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.indigo.opacity(0.9))
                    context.draw(
                        context.resolve(badge),
                        at: CGPoint(x: min(plotMinX + plotWidth - 10, x + 4), y: topPad - 1),
                        anchor: .topLeading
                    )
                }
            }
        }

        let values = plot.displayValues
        let validValues = values.compactMap { $0 }
        if !validValues.isEmpty {
            let yLow = plot.yLow
            let yRange = plot.yRange

            // Group plotted points by segmentIndex so curve paths break cleanly across track/segment gaps
            let maxBuckets = max(2, Int(plotWidth))
            var segmentRuns: [[CGPoint]] = []
            var currentRunSeg: Int?
            var currentRun: [CGPoint] = []

            func appendPlottedPoint(index idx: Int, value val: Double) {
                let segIdx = entries[idx].segmentIndex
                let x = count > 1 ? plotMinX + (CGFloat(idx) / CGFloat(count - 1)) * plotWidth : plotMinX + plotWidth * 0.5
                let normY = CGFloat((val - yLow) / yRange)
                let y = topPad + (1 - normY) * plotHeight
                let pt = CGPoint(x: x, y: y)

                if currentRunSeg != segIdx {
                    if !currentRun.isEmpty {
                        segmentRuns.append(currentRun)
                    }
                    currentRunSeg = segIdx
                    currentRun = [pt]
                } else {
                    currentRun.append(pt)
                }
            }

            if count <= maxBuckets {
                for (idx, valOpt) in values.enumerated() {
                    guard let val = valOpt else { continue }
                    appendPlottedPoint(index: idx, value: val)
                }
            } else {
                let step = Double(count) / Double(maxBuckets)
                for bucket in 0..<maxBuckets {
                    let lo = Int(floor(Double(bucket) * step))
                    let hi = min(count, max(lo + 1, Int(floor(Double(bucket + 1) * step))))
                    // Preserve segment boundaries inside buckets
                    var runStart = lo
                    while runStart < hi {
                        let segID = entries[runStart].segmentIndex
                        var runEnd = runStart + 1
                        while runEnd < hi && entries[runEnd].segmentIndex == segID {
                            runEnd += 1
                        }
                        var minV: (Int, Double)?
                        var maxV: (Int, Double)?
                        for idx in runStart..<runEnd {
                            guard let v = values[idx] else { continue }
                            if minV == nil || v < minV!.1 { minV = (idx, v) }
                            if maxV == nil || v > maxV!.1 { maxV = (idx, v) }
                        }
                        let pair = [minV, maxV].compactMap { $0 }.sorted { $0.0 < $1.0 }
                        for (idx, val) in pair {
                            appendPlottedPoint(index: idx, value: val)
                        }
                        runStart = runEnd
                    }
                }
            }
            if !currentRun.isEmpty {
                segmentRuns.append(currentRun)
            }

            for run in segmentRuns where run.count >= 2 {
                var linePath = Path()
                linePath.move(to: run[0])
                for pt in run.dropFirst() {
                    linePath.addLine(to: pt)
                }

                var areaPath = linePath
                areaPath.addLine(to: CGPoint(x: run.last!.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: run.first!.x, y: size.height))
                areaPath.closeSubpath()

                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [accentColor.opacity(0.30), accentColor.opacity(0.03)]),
                        startPoint: CGPoint(x: 0, y: topPad),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

                context.stroke(
                    linePath,
                    with: .color(accentColor),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
            }

            // Subtle Y-axis min / max labels inside left plot edge
            if plot.useMetric, let minRaw = plot.minRaw, let maxRaw = plot.maxRaw {
                let maxLabel = Text(selectedMetric.formattedValue(maxRaw, units: unitPreference))
                    .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.75))
                let minLabel = Text(selectedMetric.formattedValue(minRaw, units: unitPreference))
                    .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.75))

                context.draw(maxLabel, at: CGPoint(x: plotMinX + 6, y: 11), anchor: .topLeading)
                context.draw(minLabel, at: CGPoint(x: plotMinX + 6, y: size.height - 5), anchor: .bottomLeading)
            }
        }

        // Amber markers for detected GPS spikes
        if count > 1 {
            for spike in spikes {
                let x = plotMinX + (CGFloat(spike.flatIndex) / CGFloat(count - 1)) * plotWidth
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: 0))
                tick.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(tick, with: .color(.orange.opacity(0.55)), lineWidth: 1.5)

                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 10))
                marker.addLine(to: CGPoint(x: x - 4, y: 2))
                marker.addLine(to: CGPoint(x: x + 4, y: 2))
                marker.closeSubpath()
                context.fill(marker, with: .color(.orange))
            }
        }
    }

    // MARK: - Action Footer

    private var actionFooter: some View {
        HStack(spacing: 8) {
            // In / Out / Clear range controls
            HStack(spacing: 5) {
                Button {
                    setRangeIn()
                } label: {
                    Label("Set In", systemImage: "arrow.right.to.line")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(entries.isEmpty)
                .help("Set Selection Start at Playhead (I)")

                Button {
                    setRangeOut()
                } label: {
                    Label("Set Out", systemImage: "arrow.left.to.line")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(entries.isEmpty)
                .help("Set Selection End at Playhead (O)")

                if selectedRange != nil {
                    Button {
                        selectedRange = nil
                    } label: {
                        Image(systemName: "xmark.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Clear Selection Range (Esc)")
                }
            }

            // Spike navigator
            if !spikes.isEmpty {
                Divider()
                    .frame(height: 16)

                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(spikes.count == 1 ? "1 spike" : "\(spikes.count) spikes")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.orange)

                    Button {
                        onJumpToPreviousSpike()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Previous Spike (⌥←)")

                    Button {
                        onJumpToNextSpike()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Next Spike (⌥→)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.13), in: Capsule())
            }

            // Merge adjacent tracks or segments (remove gaps)
            if activeTarget?.isTrack == true, !segmentBreaks.isEmpty, let nearestSeg = nearestSegmentMergeIndex {
                Divider()
                    .frame(height: 16)

                if segmentBreaks.count == 1 {
                    let isTrackGap = trackBreakSet.contains(segmentBreaks[0])
                    Button {
                        onMergeAdjacentSegments(1)
                    } label: {
                        Label("Merge Gap", systemImage: "link")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.purple)
                    .controlSize(.small)
                    .fixedSize()
                    .help(isTrackGap ? "Combine Track 1 & Track 2 (Remove Gap)" : "Combine Segment 1 & Segment 2 (Remove Gap)")
                } else {
                    Menu {
                        let nearestBreakIdx = segmentBreaks[nearestSeg - 1]
                        let nearestIsTrack = trackBreakSet.contains(nearestBreakIdx)
                        Button {
                            onMergeAdjacentSegments(nearestSeg)
                        } label: {
                            Label(
                                nearestIsTrack
                                    ? "Merge Nearest Track Gap (at pt \(nearestBreakIdx + 1))"
                                    : "Merge Nearest Gap (Seg \(nearestSeg) & \(nearestSeg + 1))",
                                systemImage: "link"
                            )
                        }

                        Divider()

                        ForEach(Array(segmentBreaks.enumerated()), id: \.offset) { offset, breakIdx in
                            let secondSeg = offset + 1
                            let isTrackGap = trackBreakSet.contains(breakIdx)
                            Button {
                                onMergeAdjacentSegments(secondSeg)
                            } label: {
                                if isTrackGap,
                                   breakIdx > 0,
                                   entries.indices.contains(breakIdx) {
                                    let prevTrk = displayTrackNumber(for: entries[breakIdx - 1].trackIndex)
                                    let nextTrk = displayTrackNumber(for: entries[breakIdx].trackIndex)
                                    Text("Merge Track \(prevTrk) & Track \(nextTrk) (at pt \(breakIdx + 1))")
                                } else {
                                    Text("Merge Segments \(secondSeg) & \(secondSeg + 1) (at pt \(breakIdx + 1))")
                                }
                            }
                        }

                        Divider()

                        Button {
                            onMergeAllSegments()
                        } label: {
                            let labelText = orderedTrackIndices.count > 1
                                ? "Merge All \(orderedTrackIndices.count) Tracks (\(segmentBreaks.count + 1) Segments)"
                                : "Merge All \(segmentBreaks.count + 1) Segments"
                            Label(labelText, systemImage: "arrow.triangle.merge")
                        }
                    } label: {
                        Label("Merge Gap", systemImage: "link")
                            .font(.caption.weight(.medium))
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    #endif
                    .controlSize(.small)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.purple)
                    .fixedSize()
                    .help("Combine Adjacent Tracks or Segments (Remove Gap)")
                }
            }

            Spacer(minLength: 6)

            // File Split / Combine + Follow Playhead + Trim / Cut actions
            HStack(spacing: 6) {
                Button {
                    onSplitAtCurrentPoint()
                } label: {
                    Label("Split", systemImage: "arrow.triangle.branch")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(!canSplitAtPlayhead)
                .help("Split File at Point #\(clampedPlayhead + 1) (Part 1 ends here, Part 2 starts here)")

                Button {
                    onCombineFiles()
                } label: {
                    Label("Combine", systemImage: "plus.rectangle.on.rectangle")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Combine with Other GPX or FIT Files…")

                Divider()
                    .frame(height: 16)

                Button {
                    followPlayhead.toggle()
                } label: {
                    Label("Follow", systemImage: followPlayhead ? "location.fill" : "location")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(followPlayhead ? .accentColor : nil)
                .controlSize(.small)
                .fixedSize()
                .help("Keep Map Centered on Playhead")

                if let range = selectedRange {
                    Button {
                        onKeepRange(range)
                    } label: {
                        Label("Keep Range", systemImage: "scissors")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!canTrimRange)
                    .help("Trim Track to Keep Only Points Inside Range")

                    if activeTarget?.isTrack == true {
                        Menu {
                            Button(role: .destructive) {
                                onCutRange(range, .bridgeGap)
                            } label: {
                                Label("Delete Range (Bridge Gap)", systemImage: "minus.circle")
                            }

                            Button(role: .destructive) {
                                onCutRange(range, .splitSegment)
                            } label: {
                                Label("Delete & Split Segment", systemImage: "scissors.badge.ellipsis")
                            }
                        } label: {
                            Label("Cut", systemImage: "trash")
                                .font(.caption.weight(.medium))
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton)
                        #endif
                        .controlSize(.small)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.red)
                        .fixedSize()
                        .disabled(!canCutRange)
                        .help("Delete Points Inside Selected Range")
                    } else {
                        Button(role: .destructive) {
                            onCutRange(range, .bridgeGap)
                        } label: {
                            Label("Cut Range", systemImage: "trash")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(!canCutRange)
                        .help("Delete Points Inside Selected Range")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func stepPlayhead(by delta: Int) {
        guard !entries.isEmpty else { return }
        playheadIndex = max(0, min(clampedPlayhead + delta, entries.count - 1))
    }

    private func setRangeIn() {
        guard !entries.isEmpty else { return }
        let idx = clampedPlayhead
        let currentOut = selectedRange?.upperBound ?? (entries.count - 1)
        if idx <= currentOut {
            selectedRange = idx...currentOut
        } else {
            selectedRange = idx...(entries.count - 1)
        }
    }

    private func setRangeOut() {
        guard !entries.isEmpty else { return }
        let idx = clampedPlayhead
        let currentIn = selectedRange?.lowerBound ?? 0
        if idx >= currentIn {
            selectedRange = currentIn...idx
        } else {
            selectedRange = 0...idx
        }
    }
}

#Preview("Track Point Editor") {
    @Previewable @State var selectedMetric: TelemetryMetric = .elevation
    @Previewable @State var playheadIndex = 18
    @Previewable @State var selectedRange: ClosedRange<Int>? = 10...45
    @Previewable @State var followPlayhead = false

    let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
    let samplePoints: [TrackPoint] = (0..<60).map { i in
        let isSpike = (i == 18 || i == 42)
        return TrackPoint(
            coordinate: TrackCoordinate(
                latitude: 37.7700 + Double(i) * 0.00015 + (isSpike ? 0.008 : 0),
                longitude: -122.4200 + sin(Double(i) * 0.2) * 0.0003
            ),
            elevation: 120 + sin(Double(i) * 0.14) * 35 + Double(i) * 0.8,
            timestamp: baseDate.addingTimeInterval(Double(i * 6)),
            heartRate: 132 + Int(sin(Double(i) * 0.18) * 18)
        )
    }
    let track = Track(name: "Morning Ridge Loop", segments: [TrackSegment(points: samplePoints)])
    let model = TrackDocumentModel(format: .gpx, tracks: [track])
    let target = EditableSeriesTarget.track(track.id)
    let entries = TrackEditorEngine.points(in: model, target: target)
    let spikes = TrackEditorEngine.detectSpikes(in: entries)

    TrackPointEditorView(
        model: model,
        targets: [target],
        entries: entries,
        segmentBreaks: [],
        spikes: spikes,
        availableMetrics: [.elevation, .speed, .heartRate],
        unitPreference: .metric,
        activeTarget: .constant(target),
        selectedMetric: $selectedMetric,
        playheadIndex: $playheadIndex,
        selectedRange: $selectedRange,
        followPlayhead: $followPlayhead,
        onDeleteCurrentPoint: {},
        onKeepRange: { _ in },
        onCutRange: { _, _ in },
        onChangeMetricValue: { _, _, _ in },
        onMergeAdjacentSegments: { _ in },
        onMergeAllSegments: {},
        onSplitAtCurrentPoint: {},
        onCombineFiles: {},
        onJumpToPreviousSpike: {},
        onJumpToNextSpike: {}
    )
    .frame(width: 860)
    .padding()
}
