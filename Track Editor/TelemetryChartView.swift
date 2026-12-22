//
//  TelemetryChartView.swift
//  Track Editor
//

import Charts
import SwiftUI
import TrackCore

struct TelemetryChartView: View {
    let points: [TrackPoint]
    let availableMetrics: [TelemetryMetric]
    let unitPreference: UnitPreference

    @Binding var selectedMetric: TelemetryMetric
    @Binding var xAxis: TelemetryXAxis
    @Binding var scrubbedSample: TelemetrySample?
    var onDropTrackFiles: (([TrackDocumentModel], TrackInsertPosition) -> Void)? = nil
    var onDropError: ((String) -> Void)? = nil

    private var samples: [TelemetrySample] {
        TrackAnalytics.telemetrySeries(
            from: points,
            metric: selectedMetric,
            xAxis: xAxis,
            maxSamples: 450
        )
    }

    private var hasTimestamps: Bool {
        points.contains { $0.timestamp != nil }
    }

    private var accentColor: Color {
        switch selectedMetric {
        case .elevation: return .teal
        case .speed: return .blue
        case .heartRate: return .red
        case .cadence: return .purple
        case .power: return .orange
        case .temperature: return .cyan
        @unknown default: return .accentColor
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            headerBar
            chartBody
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .timelineFileDrop(
            onDropModels: onDropTrackFiles,
            onDropError: onDropError
        )
    }

    // MARK: - Header Controls & Live Scrubber Readout

    private var headerBar: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(availableMetrics.enumerated()), id: \.element.id) { index, metric in
                        Button {
                            selectedMetric = metric
                            scrubbedSample = nil
                        } label: {
                            Label(metric.displayName, systemImage: metric.systemImage)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    selectedMetric == metric
                                        ? AnyShapeStyle(accentColor.opacity(0.2))
                                        : AnyShapeStyle(Color.secondary.opacity(0.1)),
                                    in: Capsule()
                                )
                                .foregroundStyle(selectedMetric == metric ? accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                        .help("\(metric.displayName) (Press \(index + 1), or M / ⇧M to cycle metrics)")
                    }
                }
            }

            Spacer(minLength: 8)

            readoutSummary

            if hasTimestamps {
                Picker("X-Axis", selection: $xAxis) {
                    ForEach(TelemetryXAxis.allCases) { axis in
                        Text(axis.displayName).tag(axis)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                .onChange(of: xAxis) { _, _ in
                    scrubbedSample = nil
                }
            }
        }
    }

    @ViewBuilder
    private var readoutSummary: some View {
        if let active = scrubbedSample {
            HStack(spacing: 10) {
                Text(selectedMetric.formattedValue(active.rawValue, units: unitPreference))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(accentColor)

                Text(xAxis == .distance
                     ? TrackFormatter.distance(active.distanceMeters, units: unitPreference)
                     : TrackFormatter.duration(active.elapsedSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: Capsule())
        } else if !samples.isEmpty {
            let values = samples.map(\.rawValue)
            let minVal = values.min() ?? 0
            let maxVal = values.max() ?? 0
            HStack(spacing: 8) {
                Text("Min \(selectedMetric.formattedValue(minVal, units: unitPreference))")
                Text("·")
                Text("Max \(selectedMetric.formattedValue(maxVal, units: unitPreference))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Swift Charts Plot with Interactive Scrubber

    private var chartBody: some View {
        let currentSamples = samples
        let yValues = currentSamples.map { selectedMetric.displayValue(from: $0.rawValue, units: unitPreference) }
        let yMin = (yValues.min() ?? 0)
        let yMax = (yValues.max() ?? 1)
        let yPadding = max((yMax - yMin) * 0.1, 1.0)
        let domainLow = (selectedMetric == .elevation || selectedMetric == .temperature) ? (yMin - yPadding) : max(0, yMin - yPadding)
        let domainHigh = yMax + yPadding

        return Chart {
            ForEach(currentSamples) { sample in
                let xDisplay = displayX(for: sample)
                let yDisplay = selectedMetric.displayValue(from: sample.rawValue, units: unitPreference)

                AreaMark(
                    x: .value(xAxis.displayName, xDisplay),
                    yStart: .value("Base", domainLow),
                    yEnd: .value(selectedMetric.displayName, yDisplay)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [accentColor.opacity(0.32), accentColor.opacity(0.03)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value(xAxis.displayName, xDisplay),
                    y: .value(selectedMetric.displayName, yDisplay)
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                .foregroundStyle(accentColor)
            }

            if let active = scrubbedSample {
                let xDisplay = displayX(for: active)
                let yDisplay = selectedMetric.displayValue(from: active.rawValue, units: unitPreference)

                RuleMark(x: .value("Selected", xDisplay))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(Color.primary.opacity(0.55))

                PointMark(
                    x: .value("Selected", xDisplay),
                    y: .value(selectedMetric.displayName, yDisplay)
                )
                .symbolSize(64)
                .foregroundStyle(accentColor)
            }
        }
        .chartYScale(domain: domainLow...domainHigh)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let xNum = value.as(Double.self) {
                        Text(formatXAxisTick(xNum))
                            .font(.caption2.monospacedDigit())
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let yNum = value.as(Double.self) {
                        Text("\(Int(yNum.rounded())) \(selectedMetric.unitLabel(units: unitPreference))")
                            .font(.caption2.monospacedDigit())
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                updateScrubber(at: value.location, proxy: proxy, geo: geo, samples: currentSamples)
                            }
                            .onEnded { _ in
                                // Keep the scrubbed point visible until user clicks elsewhere or taps reset;
                                // double-tap clears it cleanly.
                            }
                    )
                    .onTapGesture(count: 2) {
                        scrubbedSample = nil
                    }
                    #if os(macOS)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            updateScrubber(at: location, proxy: proxy, geo: geo, samples: currentSamples)
                        case .ended:
                            scrubbedSample = nil
                        }
                    }
                    #endif
            }
        }
        .frame(height: 155)
    }

    private func displayX(for sample: TelemetrySample) -> Double {
        switch xAxis {
        case .distance:
            return TrackFormatter.distanceAxisValue(sample.xValue, units: unitPreference)
        case .time:
            return sample.xValue / 60.0 // minutes
        @unknown default:
            return sample.xValue
        }
    }

    private func formatXAxisTick(_ value: Double) -> String {
        switch xAxis {
        case .distance:
            let unit = TrackFormatter.distanceAxisUnitLabel(units: unitPreference)
            return String(format: "%.1f %@", value, unit)
        case .time:
            return TrackFormatter.duration(value * 60.0)
        @unknown default:
            return String(format: "%.1f", value)
        }
    }

    private func updateScrubber(
        at location: CGPoint,
        proxy: ChartProxy,
        geo: GeometryProxy,
        samples: [TelemetrySample]
    ) {
        guard !samples.isEmpty, let plotFrame = proxy.plotFrame else { return }
        let frame = geo[plotFrame]
        let relativeX = location.x - frame.origin.x
        guard relativeX >= 0, relativeX <= frame.width else { return }
        guard let targetX: Double = proxy.value(atX: relativeX) else { return }

        // Binary search for nearest sample in O(log N)
        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if displayX(for: samples[mid]) < targetX {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var best = samples[low]
        if low > 0 {
            let prev = samples[low - 1]
            if abs(displayX(for: prev) - targetX) < abs(displayX(for: best) - targetX) {
                best = prev
            }
        }
        scrubbedSample = best
    }
}
