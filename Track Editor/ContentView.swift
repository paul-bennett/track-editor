//
//  ContentView.swift
//  Track Editor
//

import MapKit
import SwiftUI
import TrackCore

struct ContentView: View {
    let document: TrackFileDocument

    @AppStorage("TrackEditor.UnitPreference") private var unitPreferenceRaw: String = UnitPreference.system.rawValue
    @AppStorage("TrackEditor.BasemapStyle") private var basemapStyleRaw: String = BasemapStyle.standard.rawValue

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var visibleTrackIDs: Set<UUID> = []
    @State private var visibleRouteIDs: Set<UUID> = []
    @State private var showWaypoints: Bool = true
    @State private var selectedWaypointID: UUID?
    @State private var selectedLapID: UUID?

    @State private var showInspector: Bool = true
    @State private var showTelemetryChart: Bool = true
    @State private var dismissWarningBanner: Bool = false

    @State private var selectedMetric: TelemetryMetric = .elevation
    @State private var chartXAxis: TelemetryXAxis = .distance
    @State private var scrubbedSample: TelemetrySample?

    private var model: TrackDocumentModel { document.model }

    private var unitPreference: UnitPreference {
        UnitPreference(rawValue: unitPreferenceRaw) ?? .system
    }

    private var basemapStyle: BasemapStyle {
        BasemapStyle(rawValue: basemapStyleRaw) ?? .standard
    }

    private var activePoints: [TrackPoint] {
        var pts: [TrackPoint] = []
        for track in model.tracks where visibleTrackIDs.contains(track.id) {
            pts.append(contentsOf: track.allPoints)
        }
        if pts.isEmpty {
            for route in model.routes where visibleRouteIDs.contains(route.id) {
                pts.append(contentsOf: route.points)
            }
        }
        return pts
    }

    private var availableMetrics: [TelemetryMetric] {
        TrackAnalytics.availableMetrics(in: activePoints)
    }

    private var selectedLap: LapSummary? {
        guard let selectedLapID else { return nil }
        return model.laps.first { $0.id == selectedLapID }
    }

    private var statistics: TrackStatistics {
        TrackAnalytics.statistics(
            for: model,
            visibleTrackIDs: visibleTrackIDs,
            visibleRouteIDs: visibleRouteIDs,
            selectedLap: selectedLap
        )
    }

    private var mapGeometry: PreparedMapGeometry {
        PreparedMapGeometry(
            document: model,
            visibleTrackIDs: visibleTrackIDs,
            visibleRouteIDs: visibleRouteIDs,
            showWaypoints: showWaypoints
        )
    }

    private var selectedWaypoint: Waypoint? {
        guard let selectedWaypointID else { return nil }
        return model.waypoints.first { $0.id == selectedWaypointID }
    }

    var body: some View {
        #if os(visionOS)
        HStack(spacing: 0) {
            mainCanvasContent
            if showInspector {
                Divider()
                inspectorContent
                    .frame(width: 310)
            }
        }
        .navigationTitle(model.displayTitle)
        .toolbar { toolbarContent }
        .onAppear { initializeState() }
        .onChange(of: availableMetrics) { _, newMetrics in
            if !newMetrics.contains(selectedMetric), let first = newMetrics.first {
                selectedMetric = first
            }
        }
        #else
        mainCanvasContent
            .navigationTitle(model.displayTitle)
            .inspector(isPresented: $showInspector) {
                inspectorContent
                    .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
            }
            .toolbar { toolbarContent }
            .onAppear { initializeState() }
            .onChange(of: availableMetrics) { _, newMetrics in
                if !newMetrics.contains(selectedMetric), let first = newMetrics.first {
                    selectedMetric = first
                }
            }
        #endif
    }

    private var mainCanvasContent: some View {
        VStack(spacing: 0) {
            if !model.warnings.isEmpty && !dismissWarningBanner {
                warningBanner
            }

            ZStack(alignment: .bottomLeading) {
                if model.hasGPSData {
                    TrackMapCanvasView(
                        geometry: mapGeometry,
                        basemapStyle: basemapStyle,
                        scrubbedCoordinate: scrubbedSample?.coordinate,
                        cameraPosition: $cameraPosition,
                        selectedWaypointID: $selectedWaypointID
                    )
                } else {
                    indoorEmptyMapState
                }

                if let wp = selectedWaypoint {
                    waypointCallout(wp)
                        .padding(14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showTelemetryChart && !availableMetrics.isEmpty {
                Divider()
                TelemetryChartView(
                    points: activePoints,
                    availableMetrics: availableMetrics,
                    unitPreference: unitPreference,
                    selectedMetric: $selectedMetric,
                    xAxis: $chartXAxis,
                    scrubbedSample: $scrubbedSample
                )
            }
        }
    }

    private var inspectorContent: some View {
        TrackInspectorView(
            model: model,
            stats: statistics,
            unitPreference: unitPreference,
            visibleTrackIDs: $visibleTrackIDs,
            visibleRouteIDs: $visibleRouteIDs,
            showWaypoints: $showWaypoints,
            selectedWaypointID: $selectedWaypointID,
            selectedLapID: $selectedLapID,
            onFocusTrack: focusOnTrack,
            onFocusRoute: focusOnRoute,
            onFocusWaypoint: focusOnWaypoint,
            onFocusLap: focusOnLap
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.hasGPSData {
                Button {
                    fitAllVisible()
                } label: {
                    Label("Fit Track", systemImage: "scope")
                }
                .help("Fit Track to Map")
                .keyboardShortcut("0", modifiers: .command)

                Menu {
                    ForEach(BasemapStyle.allCases) { style in
                        Button {
                            basemapStyleRaw = style.rawValue
                        } label: {
                            Label(style.displayName, systemImage: style.systemImage)
                        }
                    }
                } label: {
                    Label("Basemap", systemImage: basemapStyle.systemImage)
                }
                .help("Basemap Style (\(basemapStyle.displayName))")
            }

            Menu {
                ForEach(UnitPreference.allCases) { pref in
                    Button {
                        unitPreferenceRaw = pref.rawValue
                    } label: {
                        HStack {
                            Text(pref.displayName)
                            if pref == unitPreference {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Label("Units", systemImage: "ruler")
            }
            .help("Measurement Units (\(unitPreference.displayName))")

            if !availableMetrics.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showTelemetryChart.toggle()
                    }
                } label: {
                    Label("Telemetry Chart", systemImage: showTelemetryChart ? "chart.xyaxis.line" : "chart.line.uptrend.xyaxis")
                }
                .help(showTelemetryChart ? "Hide Telemetry Chart" : "Show Telemetry Chart")
            }

            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(showInspector ? "Hide Inspector" : "Show Inspector")
        }
    }

    // MARK: - Subviews

    private var warningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.warnings.first?.message ?? "File loaded with warnings.")
                    .font(.caption.weight(.medium))
                if model.warnings.count > 1 {
                    Text("+\(model.warnings.count - 1) additional notice(s) in Inspector")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                withAnimation { dismissWarningBanner = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }

    private var indoorEmptyMapState: some View {
        ContentUnavailableView {
            Label("No GPS Coordinates", systemImage: "figure.indoor.cycle")
        } description: {
            Text("This \(model.format.displayName) file contains indoor or non-GPS activity data. Review summary statistics in the inspector and scrub telemetry below.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private func waypointCallout(_ waypoint: Waypoint) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "mappin.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 3) {
                Text(waypoint.displayName)
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    Text(String(format: "%.5f, %.5f", waypoint.coordinate.latitude, waypoint.coordinate.longitude))
                    if let ele = waypoint.elevation {
                        Text("· \(TrackFormatter.elevation(ele, units: unitPreference))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

                if let desc = waypoint.description ?? waypoint.comment, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Button {
                withAnimation { selectedWaypointID = nil }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }

    // MARK: - Actions

    private func initializeState() {
        visibleTrackIDs = Set(model.tracks.map(\.id))
        visibleRouteIDs = Set(model.routes.map(\.id))

        let metrics = TrackAnalytics.availableMetrics(in: model.allTrackPoints.isEmpty ? model.routes.flatMap(\.points) : model.allTrackPoints)
        if let first = metrics.first {
            selectedMetric = first
        }
        if !model.hasGPSData {
            chartXAxis = .time
        }
        fitAllVisible(animated: false)
    }

    private func fitAllVisible(animated: Bool = true) {
        guard let bounds = TrackAnalytics.bounds(
            for: model,
            visibleTrackIDs: visibleTrackIDs,
            visibleRouteIDs: visibleRouteIDs,
            includeWaypoints: showWaypoints
        ) else { return }

        let target: MapCameraPosition = .region(bounds.coordinateRegion(paddingFactor: 1.25))
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) { cameraPosition = target }
        } else {
            cameraPosition = target
        }
    }

    private func focusOnTrack(_ track: Track) {
        guard let bounds = TrackAnalytics.bounds(for: track.allCoordinates) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            cameraPosition = .region(bounds.coordinateRegion(paddingFactor: 1.25))
        }
    }

    private func focusOnRoute(_ route: Route) {
        guard let bounds = TrackAnalytics.bounds(for: route.coordinates) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            cameraPosition = .region(bounds.coordinateRegion(paddingFactor: 1.25))
        }
    }

    private func focusOnWaypoint(_ waypoint: Waypoint) {
        let region = MKCoordinateRegion(
            center: waypoint.coordinate.clCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        )
        withAnimation(.easeInOut(duration: 0.3)) {
            cameraPosition = .region(region)
        }
    }

    private func focusOnLap(_ lap: LapSummary) {
        var coords: [TrackCoordinate] = []
        if let start = lap.startCoordinate { coords.append(start) }
        if let end = lap.endCoordinate { coords.append(end) }

        if let startT = lap.startTime, let endT = lap.timestamp {
            let lapCoords = model.allTrackPoints
                .filter { pt in
                    guard let t = pt.timestamp else { return false }
                    return t >= startT && t <= endT
                }
                .compactMap(\.coordinate)
            if !lapCoords.isEmpty {
                coords = lapCoords
            }
        }

        if let bounds = TrackAnalytics.bounds(for: coords) {
            withAnimation(.easeInOut(duration: 0.3)) {
                cameraPosition = .region(bounds.coordinateRegion(paddingFactor: 1.35))
            }
        }
    }
}

#Preview {
    ContentView(document: .previewSample)
}
