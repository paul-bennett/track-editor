//
//  ContentView.swift
//  Track Editor
//

import MapKit
import SwiftUI
import TrackCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct ContentView: View {
    @Binding var document: TrackFileDocument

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

    // GPX Editing state
    @State private var isEditingTrack: Bool = false
    @State private var activeEditTarget: EditableSeriesTarget?
    @State private var playheadIndex: Int = 0
    @State private var selectedEditRange: ClosedRange<Int>?
    @State private var followPlayhead: Bool = false

    // Export GPX Copy / FIT-to-GPX / Split & Combine state
    @State private var showExportGPXSheet: Bool = false
    @State private var exportDocument: GPXExportDocument?
    @State private var exportErrorMessage: String?
    @State private var dropErrorMessage: String?
    @State private var showSplitFileSheet: Bool = false
    @State private var showCombineFilesSheet: Bool = false
    @State private var preloadedCombineModels: [TrackDocumentModel] = []
    @State private var preloadedCombinePosition: TrackInsertPosition = .end
    @State private var pendingPlayheadIndexAfterTargetChange: Int?

    private var model: TrackDocumentModel { document.model }

    private var unitPreference: UnitPreference {
        UnitPreference(rawValue: unitPreferenceRaw) ?? .system
    }

    private var basemapStyle: BasemapStyle {
        BasemapStyle(rawValue: basemapStyleRaw) ?? .standard
    }

    private var editableTargets: [EditableSeriesTarget] {
        TrackEditorEngine.editableTargets(in: model)
    }

    private var canEditDirectly: Bool {
        model.format == .gpx && !editableTargets.isEmpty
    }

    private var resolvedEditTarget: EditableSeriesTarget? {
        if let current = activeEditTarget, editableTargets.contains(current) {
            return current
        }
        return editableTargets.first
    }

    private var editEntries: [EditablePointEntry] {
        guard isEditingTrack, let target = resolvedEditTarget else { return [] }
        return TrackEditorEngine.points(in: model, target: target)
    }

    private var editSegmentBreaks: [Int] {
        TrackEditorEngine.segmentBreakIndices(in: editEntries)
    }

    private var detectedSpikes: [DetectedSpike] {
        TrackEditorEngine.detectSpikes(in: editEntries)
    }

    private var clampedPlayheadIndex: Int {
        guard !editEntries.isEmpty else { return 0 }
        return max(0, min(playheadIndex, editEntries.count - 1))
    }

    private var canSplitAtPlayhead: Bool {
        isEditingTrack
            && resolvedEditTarget != nil
            && editEntries.count >= 3
            && clampedPlayheadIndex >= 1
            && clampedPlayheadIndex <= editEntries.count - 2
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

    private var editTargetPoints: [TrackPoint] {
        editEntries.map(\.point)
    }

    private var availableMetrics: [TelemetryMetric] {
        if isEditingTrack {
            var metrics = TrackAnalytics.availableMetrics(in: editTargetPoints)
            if !metrics.contains(.speed) {
                let impliedSpeedCount = editEntries.reduce(0) { count, entry in
                    let spd = entry.point.speed ?? entry.impliedSpeedFromPrevious
                    return count + ((spd?.isFinite == true) ? 1 : 0)
                }
                if impliedSpeedCount >= 2 {
                    if let eleIdx = metrics.firstIndex(of: .elevation) {
                        metrics.insert(.speed, at: eleIdx + 1)
                    } else {
                        metrics.insert(.speed, at: 0)
                    }
                }
            }
            return metrics
        }
        return TrackAnalytics.availableMetrics(in: activePoints)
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

    private var inspectedEditPoint: InspectedEditPoint? {
        guard isEditingTrack, !editEntries.isEmpty else { return nil }
        let idx = clampedPlayheadIndex
        let entry = editEntries[idx]
        let spike = detectedSpikes.first { $0.flatIndex == idx }
        return InspectedEditPoint(
            entry: entry,
            totalPoints: editEntries.count,
            spike: spike,
            canDelete: editEntries.count > 1
        )
    }

    private var mapEditOverlay: MapEditOverlay? {
        guard isEditingTrack, !editEntries.isEmpty else { return nil }

        let count = editEntries.count
        let idx = clampedPlayheadIndex
        let spikeSet = Set(detectedSpikes.map(\.flatIndex))

        let makeVertex: (EditablePointEntry) -> MapEditOverlay.EditableVertex? = { entry in
            guard let coord = entry.point.coordinate else { return nil }
            let inRange = selectedEditRange?.contains(entry.flatIndex) ?? false
            let prevCoord: TrackCoordinate?
            if entry.flatIndex > 0,
               editEntries[entry.flatIndex - 1].segmentIndex == entry.segmentIndex {
                prevCoord = editEntries[entry.flatIndex - 1].point.coordinate
            } else {
                prevCoord = nil
            }
            let nextCoord: TrackCoordinate?
            if entry.flatIndex + 1 < count,
               editEntries[entry.flatIndex + 1].segmentIndex == entry.segmentIndex {
                nextCoord = editEntries[entry.flatIndex + 1].point.coordinate
            } else {
                nextCoord = nil
            }
            return MapEditOverlay.EditableVertex(
                id: entry.id,
                flatIndex: entry.flatIndex,
                coordinate: coord,
                previousCoordinate: prevCoord,
                nextCoordinate: nextCoord,
                isSpike: spikeSet.contains(entry.flatIndex),
                isInSelectedRange: inRange
            )
        }

        let activeVertex = makeVertex(editEntries[idx])

        // Local ±25 vertex window for fast, surgical map interaction
        let windowRadius = 25
        let winLow = max(0, idx - windowRadius)
        let winHigh = min(count - 1, idx + windowRadius)

        var neighborVertices: [MapEditOverlay.EditableVertex] = []
        neighborVertices.reserveCapacity(winHigh - winLow)
        var localPolylineSegments: [[TrackCoordinate]] = []
        var currentSegIndex: Int?
        var currentSegCoords: [TrackCoordinate] = []

        for i in winLow...winHigh {
            let entry = editEntries[i]
            if i != idx, let vertex = makeVertex(entry) {
                neighborVertices.append(vertex)
            }
            if let coord = entry.point.coordinate {
                if currentSegIndex != entry.segmentIndex {
                    if currentSegCoords.count >= 2 {
                        localPolylineSegments.append(currentSegCoords)
                    }
                    currentSegIndex = entry.segmentIndex
                    currentSegCoords = [coord]
                } else {
                    currentSegCoords.append(coord)
                }
            }
        }
        if currentSegCoords.count >= 2 {
            localPolylineSegments.append(currentSegCoords)
        }

        // Dashed green preview showing the bridged segment if the active point is deleted
        var deletePreviewSegment: [TrackCoordinate] = []
        if idx > 0 && idx < count - 1 {
            let prev = editEntries[idx - 1]
            let curr = editEntries[idx]
            let next = editEntries[idx + 1]
            if prev.segmentIndex == curr.segmentIndex,
               next.segmentIndex == curr.segmentIndex,
               let prevCoord = prev.point.coordinate,
               let nextCoord = next.point.coordinate {
                deletePreviewSegment = [prevCoord, nextCoord]
            }
        }

        // Selected range and excluded head/tail overlays
        var selectedRangeSegments: [[TrackCoordinate]] = []
        var excludedRangeSegments: [[TrackCoordinate]] = []

        if let range = selectedEditRange {
            let lo = max(0, min(range.lowerBound, count - 1))
            let hi = max(lo, min(range.upperBound, count - 1))

            selectedRangeSegments = groupedCoordinates(in: editEntries, from: lo, through: hi, maxPointsPerSegment: 1500)
            if lo > 0 {
                excludedRangeSegments.append(
                    contentsOf: groupedCoordinates(in: editEntries, from: 0, through: lo, maxPointsPerSegment: 800)
                )
            }
            if hi < count - 1 {
                excludedRangeSegments.append(
                    contentsOf: groupedCoordinates(in: editEntries, from: hi, through: count - 1, maxPointsPerSegment: 800)
                )
            }
        }

        return MapEditOverlay(
            activeVertex: activeVertex,
            neighborVertices: neighborVertices,
            localPolylineSegments: localPolylineSegments,
            deletePreviewSegment: deletePreviewSegment,
            selectedRangeSegments: selectedRangeSegments,
            excludedRangeSegments: excludedRangeSegments
        )
    }

    private var defaultExportFileName: String {
        let base: String
        if let fileName = model.fileName, !fileName.isEmpty {
            base = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        } else {
            base = model.displayTitle
        }
        return model.format == .gpx ? "\(base) (Edited).gpx" : "\(base).gpx"
    }

    var body: some View {
        Group {
            #if os(visionOS)
            HStack(spacing: 0) {
                mainCanvasContent
                if showInspector {
                    Divider()
                    inspectorContent
                        .frame(width: 310)
                }
            }
            #else
            mainCanvasContent
                .inspector(isPresented: $showInspector) {
                    inspectorContent
                        .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
                }
            #endif
        }
        .navigationTitle(model.displayTitle)
        .toolbar { toolbarContent }
        .focusedSceneValue(
            \.editModeCommandsActions,
            EditModeCommandsActions(
                canEdit: canEditDirectly,
                isEditing: isEditingTrack,
                toggleEditMode: toggleEditMode,
                canSplitAtCurrentPoint: canSplitAtPlayhead,
                splitAtCurrentPoint: { showSplitFileSheet = true },
                combineFiles: { showCombineFilesSheet = true }
            )
        )
        .focusedSceneValue(
            \.metricCommandsActions,
            MetricCommandsActions(
                availableMetrics: availableMetrics,
                selectedMetric: selectedMetric,
                selectMetric: { _ = selectMetric($0) },
                cycleMetric: { _ = cycleMetric(by: $0) }
            )
        )
        .modifier(
            TrackKeyboardHandler(
                isEditModeEnabled: isEditingTrack,
                onCycleMetric: { cycleMetric(by: $0) },
                onSelectMetricIndex: { selectMetric(at: $0) },
                onStep: { stepPlayhead(by: $0) },
                onDelete: deleteCurrentPoint,
                onSetIn: setRangeInAtPlayhead,
                onSetOut: setRangeOutAtPlayhead,
                onPreviousSpike: jumpToPreviousSpike,
                onNextSpike: jumpToNextSpike,
                onClearRange: {
                    guard selectedEditRange != nil else { return false }
                    selectedEditRange = nil
                    return true
                }
            )
        )
        .onAppear { initializeState() }
        .onChange(of: availableMetrics) { _, newMetrics in
            if !newMetrics.contains(selectedMetric), let first = newMetrics.first {
                selectedMetric = first
            }
        }
        .onChange(of: document.model) { _, _ in
            reconcileStateAfterModelChange()
        }
        .onChange(of: activeEditTarget) { _, newTarget in
            if let pending = pendingPlayheadIndexAfterTargetChange {
                playheadIndex = pending
                pendingPlayheadIndexAfterTargetChange = nil
            } else {
                playheadIndex = 0
            }
            selectedEditRange = nil
            if let newTarget {
                ensureTargetVisible(newTarget)
            }
        }
        .fileExporter(
            isPresented: $showExportGPXSheet,
            document: exportDocument,
            contentType: .gpx,
            defaultFilename: defaultExportFileName
        ) { result in
            if case .failure(let error) = result {
                exportErrorMessage = error.localizedDescription
            }
            exportDocument = nil
        }
        .alert("Export Failed", isPresented: Binding(
            get: { exportErrorMessage != nil },
            set: { if !$0 { exportErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { exportErrorMessage = nil }
        } message: {
            Text(exportErrorMessage ?? "Could not export GPX file.")
        }
        .alert("Could Not Insert Dropped File", isPresented: Binding(
            get: { dropErrorMessage != nil },
            set: { if !$0 { dropErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { dropErrorMessage = nil }
        } message: {
            Text(dropErrorMessage ?? "The dropped file could not be read as a GPX or FIT track.")
        }
        .sheet(isPresented: $showSplitFileSheet) {
            if let target = resolvedEditTarget {
                SplitTrackSheet(
                    model: model,
                    target: target,
                    splitIndex: clampedPlayheadIndex,
                    canTrimCurrentDocument: canEditDirectly,
                    unitPreference: unitPreference,
                    onTrimCurrentToFirst: { trimmedFirst in
                        applyTrimmedSplitFirstHalf(trimmedFirst)
                    }
                )
            }
        }
        .sheet(
            isPresented: $showCombineFilesSheet,
            onDismiss: {
                preloadedCombineModels = []
                preloadedCombinePosition = .end
            }
        ) {
            CombineTracksSheet(
                currentModel: model,
                canUpdateCurrentDocument: model.format == .gpx,
                unitPreference: unitPreference,
                preloadedModels: preloadedCombineModels,
                preloadedPosition: preloadedCombinePosition,
                onApplyToCurrentDocument: { combinedModel in
                    applyCombinedDocument(combinedModel)
                }
            )
        }
    }

    // MARK: - Main Canvas & Bottom Drawer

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
                        editOverlay: mapEditOverlay,
                        followActiveVertex: isEditingTrack && followPlayhead,
                        onSelectVertex: { selectedIndex in
                            playheadIndex = selectedIndex
                        },
                        onMoveVertex: { movedIndex, newCoordinate in
                            movePoint(at: movedIndex, to: newCoordinate)
                        },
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

            if isEditingTrack {
                Divider()
                TrackPointEditorView(
                    model: model,
                    targets: editableTargets,
                    entries: editEntries,
                    segmentBreaks: editSegmentBreaks,
                    spikes: detectedSpikes,
                    availableMetrics: availableMetrics,
                    unitPreference: unitPreference,
                    activeTarget: Binding(
                        get: { resolvedEditTarget },
                        set: { activeEditTarget = $0 }
                    ),
                    selectedMetric: $selectedMetric,
                    playheadIndex: $playheadIndex,
                    selectedRange: $selectedEditRange,
                    followPlayhead: $followPlayhead,
                    onDeleteCurrentPoint: deleteCurrentPoint,
                    onKeepRange: keepSelectedRange,
                    onCutRange: cutSelectedRange,
                    onChangeMetricValue: updatePointMetric,
                    onMergeAdjacentSegments: mergeAdjacentSegments,
                    onMergeAllSegments: mergeAllSegments,
                    onSplitAtCurrentPoint: { showSplitFileSheet = true },
                    onCombineFiles: { showCombineFilesSheet = true },
                    onJumpToPreviousSpike: jumpToPreviousSpike,
                    onJumpToNextSpike: jumpToNextSpike,
                    onDropTrackFiles: { models, position in
                        handleDroppedTrackModels(models, at: position)
                    },
                    onDropError: { message in
                        dropErrorMessage = message
                    }
                )
            } else if showTelemetryChart && !availableMetrics.isEmpty {
                Divider()
                TelemetryChartView(
                    points: activePoints,
                    availableMetrics: availableMetrics,
                    unitPreference: unitPreference,
                    selectedMetric: $selectedMetric,
                    xAxis: $chartXAxis,
                    scrubbedSample: $scrubbedSample,
                    onDropTrackFiles: { models, position in
                        handleDroppedTrackModels(models, at: position)
                    },
                    onDropError: { message in
                        dropErrorMessage = message
                    }
                )
            }
        }
    }

    private var inspectorContent: some View {
        TrackInspectorView(
            model: model,
            stats: statistics,
            unitPreference: unitPreference,
            selectedEditPoint: inspectedEditPoint,
            visibleTrackIDs: $visibleTrackIDs,
            visibleRouteIDs: $visibleRouteIDs,
            showWaypoints: $showWaypoints,
            selectedWaypointID: $selectedWaypointID,
            selectedLapID: $selectedLapID,
            onFocusTrack: focusOnTrack,
            onFocusRoute: focusOnRoute,
            onFocusWaypoint: focusOnWaypoint,
            onFocusLap: focusOnLap,
            onZoomToSelectedPoint: { centerMapOnPlayhead(animated: true) },
            onDeleteSelectedPoint: deleteCurrentPoint,
            onSetRangeIn: setRangeInAtPlayhead,
            onSetRangeOut: setRangeOutAtPlayhead,
            canSplitAtSelectedPoint: canSplitAtPlayhead,
            onSplitAtSelectedPoint: { showSplitFileSheet = true },
            onCombineFiles: { showCombineFilesSheet = true }
        )
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if canEditDirectly {
                Button {
                    toggleEditMode()
                } label: {
                    Label(
                        isEditingTrack ? "Done" : "Edit",
                        systemImage: isEditingTrack ? "checkmark.circle.fill" : "pencil.line"
                    )
                }
                .tint(isEditingTrack ? .accentColor : nil)
                .help(isEditingTrack ? "Exit Edit Mode (⌘E)" : "Enter Edit Mode (⌘E)")
            }

            if !editableTargets.isEmpty {
                Button {
                    exportDocument = GPXExportDocument(model: model)
                    showExportGPXSheet = true
                } label: {
                    Label(
                        model.format == .gpx ? "Export GPX Copy" : "Export as GPX",
                        systemImage: "square.and.arrow.up"
                    )
                }
                .help(model.format == .gpx ? "Save a GPX Copy…" : "Export FIT Activity as an Editable GPX File…")
            }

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

            if !isEditingTrack && !availableMetrics.isEmpty {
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

    // MARK: - Edit Actions

    private func toggleEditMode() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isEditingTrack.toggle()
        }
        if isEditingTrack {
            scrubbedSample = nil
            selectedEditRange = nil
            if let existing = activeEditTarget, editableTargets.contains(existing) {
                // Keep current target
            } else {
                activeEditTarget = editableTargets.first
            }
            if let target = resolvedEditTarget {
                ensureTargetVisible(target)
            }
            playheadIndex = min(playheadIndex, max(0, editEntries.count - 1))
        } else {
            selectedEditRange = nil
        }
    }

    private func stepPlayhead(by delta: Int) {
        guard !editEntries.isEmpty else { return }
        playheadIndex = max(0, min(clampedPlayheadIndex + delta, editEntries.count - 1))
    }

    private func setRangeInAtPlayhead() {
        guard !editEntries.isEmpty else { return }
        let idx = clampedPlayheadIndex
        let currentOut = selectedEditRange?.upperBound ?? (editEntries.count - 1)
        selectedEditRange = idx <= currentOut ? (idx...currentOut) : (idx...(editEntries.count - 1))
    }

    private func setRangeOutAtPlayhead() {
        guard !editEntries.isEmpty else { return }
        let idx = clampedPlayheadIndex
        let currentIn = selectedEditRange?.lowerBound ?? 0
        selectedEditRange = idx >= currentIn ? (currentIn...idx) : (0...idx)
    }

    private func movePoint(at flatIndex: Int, to coordinate: TrackCoordinate) {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        var updatedModel = document.model
        guard TrackEditorEngine.movePoint(
            in: &updatedModel,
            target: target,
            at: flatIndex,
            to: coordinate
        ) else { return }

        document.model = updatedModel
        playheadIndex = flatIndex
    }

    private func updatePointMetric(at flatIndex: Int, metric: TelemetryMetric, rawValue: Double) {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        var updatedModel = document.model
        guard TrackEditorEngine.setMetricValue(
            in: &updatedModel,
            target: target,
            at: flatIndex,
            metric: metric,
            rawValue: rawValue
        ) else { return }

        document.model = updatedModel
        playheadIndex = flatIndex
    }

    private func mergeAdjacentSegments(secondSegmentIndex: Int) {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        var updatedModel = document.model
        guard TrackEditorEngine.mergeAdjacentSegments(
            in: &updatedModel,
            target: target,
            secondSegmentIndex: secondSegmentIndex
        ) else { return }

        document.model = updatedModel
    }

    private func mergeAllSegments() {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        var updatedModel = document.model
        guard TrackEditorEngine.mergeAllSegments(
            in: &updatedModel,
            target: target
        ) else { return }

        document.model = updatedModel
    }

    private func applyTrimmedSplitFirstHalf(_ trimmedFirst: TrackDocumentModel) {
        var updated = trimmedFirst
        // Preserve the open document's filename & metadata title when trimming in-place
        updated.fileName = document.model.fileName
        updated.metadata.name = document.model.metadata.name
        document.model = updated
        selectedEditRange = nil
        playheadIndex = max(0, TrackEditorEngine.points(in: updated, target: resolvedEditTarget ?? .allTracks).count - 1)
        fitAllVisible(animated: true)
    }

    private func applyCombinedDocument(_ combinedModel: TrackDocumentModel) {
        var updated = combinedModel
        updated.fileName = document.model.fileName
        document.model = updated
        visibleTrackIDs = Set(updated.tracks.map(\.id))
        visibleRouteIDs = Set(updated.routes.map(\.id))
        selectedEditRange = nil
        if isEditingTrack {
            activeEditTarget = TrackEditorEngine.editableTargets(in: updated).first
            playheadIndex = 0
        }
        fitAllVisible(animated: true)
    }

    private func handleDroppedTrackModels(
        _ droppedModels: [TrackDocumentModel],
        at position: TrackInsertPosition
    ) {
        guard !droppedModels.isEmpty else { return }

        if model.format == .gpx {
            let previousPointCount = isEditingTrack ? editEntries.count : 0
            guard let updated = TrackEditorEngine.insertDocuments(
                droppedModels,
                into: document.model,
                at: position,
                mode: .separateTracks
            ) else {
                dropErrorMessage = "The dropped file did not contain any track or route points to insert."
                return
            }

            document.model = updated
            visibleTrackIDs = Set(updated.tracks.map(\.id))
            visibleRouteIDs = Set(updated.routes.map(\.id))
            selectedEditRange = nil
            scrubbedSample = nil

            if isEditingTrack {
                let nextTarget = TrackEditorEngine.editableTargets(in: updated).first
                let newEntries = nextTarget.map { TrackEditorEngine.points(in: updated, target: $0) } ?? []
                let targetPlayhead: Int
                switch position {
                case .start:
                    targetPlayhead = 0
                case .end:
                    targetPlayhead = min(previousPointCount, max(0, newEntries.count - 1))
                @unknown default:
                    targetPlayhead = 0
                }
                if activeEditTarget != nextTarget {
                    pendingPlayheadIndexAfterTargetChange = targetPlayhead
                    activeEditTarget = nextTarget
                }
                playheadIndex = targetPlayhead
            }

            fitAllVisible(animated: true)
        } else {
            // FIT documents are read-only; pre-populate the Combine sheet so the user
            // can review order and export a combined GPX file in one click.
            preloadedCombineModels = droppedModels
            preloadedCombinePosition = position
            showCombineFilesSheet = true
        }
    }

    private func deleteCurrentPoint() {
        let previousCount = editEntries.count
        guard isEditingTrack,
              let target = resolvedEditTarget,
              previousCount > 1 else { return }

        let targetIdx = clampedPlayheadIndex
        var updatedModel = document.model
        guard TrackEditorEngine.deletePoint(in: &updatedModel, target: target, at: targetIdx) else { return }

        document.model = updatedModel

        // Keep playhead on the next point (or the new last point if we deleted the final point)
        let newCount = max(0, previousCount - 1)
        playheadIndex = min(targetIdx, max(0, newCount - 1))

        if let range = selectedEditRange {
            if newCount == 0 {
                selectedEditRange = nil
            } else if targetIdx < range.lowerBound {
                let newLo = max(0, range.lowerBound - 1)
                let newHi = max(newLo, min(range.upperBound - 1, newCount - 1))
                selectedEditRange = newLo...newHi
            } else if range.contains(targetIdx) {
                if range.lowerBound == range.upperBound {
                    selectedEditRange = nil
                } else {
                    let newLo = min(range.lowerBound, newCount - 1)
                    let newHi = max(newLo, min(range.upperBound - 1, newCount - 1))
                    selectedEditRange = newLo...newHi
                }
            }
        }
    }

    private func keepSelectedRange(_ range: ClosedRange<Int>) {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        var updatedModel = document.model
        guard TrackEditorEngine.keepRange(in: &updatedModel, target: target, range: range) else { return }

        document.model = updatedModel
        selectedEditRange = nil
        playheadIndex = 0
        fitAllVisible(animated: true)
    }

    private func cutSelectedRange(_ range: ClosedRange<Int>, mode: CutRangeMode) {
        guard isEditingTrack, let target = resolvedEditTarget else { return }
        let remaining = editEntries.count - (range.upperBound - range.lowerBound + 1)
        guard remaining >= 1 else { return }

        var updatedModel = document.model
        guard TrackEditorEngine.cutRange(in: &updatedModel, target: target, range: range, mode: mode) else { return }

        document.model = updatedModel
        selectedEditRange = nil
        playheadIndex = min(range.lowerBound, max(0, remaining - 1))
    }

    private func jumpToNextSpike() {
        guard let firstSpike = detectedSpikes.first else { return }
        let current = clampedPlayheadIndex
        let next = detectedSpikes.first { $0.flatIndex > current } ?? firstSpike
        playheadIndex = next.flatIndex
        centerMapOnPlayhead(animated: true)
    }

    private func jumpToPreviousSpike() {
        guard let lastSpike = detectedSpikes.last else { return }
        let current = clampedPlayheadIndex
        let prev = detectedSpikes.last { $0.flatIndex < current } ?? lastSpike
        playheadIndex = prev.flatIndex
        centerMapOnPlayhead(animated: true)
    }

    private func centerMapOnPlayhead(animated: Bool) {
        guard !editEntries.isEmpty,
              let coord = editEntries[clampedPlayheadIndex].point.coordinate else { return }
        let region = MKCoordinateRegion(
            center: coord.clCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)
        )
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                cameraPosition = .region(region)
            }
        } else {
            cameraPosition = .region(region)
        }
    }

    private func ensureTargetVisible(_ target: EditableSeriesTarget) {
        switch target {
        case .allTracks:
            visibleTrackIDs.formUnion(model.tracks.map(\.id))
        case .track(let id):
            visibleTrackIDs.insert(id)
        case .route(let id):
            visibleRouteIDs.insert(id)
        @unknown default:
            break
        }
    }

    private func reconcileStateAfterModelChange() {
        // Ensure any restored tracks/routes (e.g., via Undo) stay visible
        let allTrackIDs = Set(model.tracks.map(\.id))
        let allRouteIDs = Set(model.routes.map(\.id))
        visibleTrackIDs = visibleTrackIDs.intersection(allTrackIDs)
        visibleRouteIDs = visibleRouteIDs.intersection(allRouteIDs)
        if visibleTrackIDs.isEmpty && !allTrackIDs.isEmpty {
            visibleTrackIDs = allTrackIDs
        }
        if visibleRouteIDs.isEmpty && !allRouteIDs.isEmpty {
            visibleRouteIDs = allRouteIDs
        }

        if isEditingTrack {
            let count = editEntries.count
            if count == 0 {
                isEditingTrack = false
                selectedEditRange = nil
                playheadIndex = 0
            } else {
                playheadIndex = max(0, min(playheadIndex, count - 1))
                if let range = selectedEditRange {
                    let lo = max(0, min(range.lowerBound, count - 1))
                    let hi = max(lo, min(range.upperBound, count - 1))
                    selectedEditRange = lo...hi
                }
            }
        }
    }

    private func groupedCoordinates(
        in entries: [EditablePointEntry],
        from lower: Int,
        through upper: Int,
        maxPointsPerSegment: Int
    ) -> [[TrackCoordinate]] {
        guard lower <= upper, lower >= 0, upper < entries.count else { return [] }
        var segments: [[TrackCoordinate]] = []
        var currentSeg: Int?
        var currentCoords: [TrackCoordinate] = []

        for idx in lower...upper {
            let entry = entries[idx]
            guard let coord = entry.point.coordinate else { continue }
            if currentSeg != entry.segmentIndex {
                if currentCoords.count >= 2 {
                    segments.append(TrackAnalytics.simplifyPolyline(currentCoords, maxPoints: maxPointsPerSegment))
                }
                currentSeg = entry.segmentIndex
                currentCoords = [coord]
            } else {
                currentCoords.append(coord)
            }
        }
        if currentCoords.count >= 2 {
            segments.append(TrackAnalytics.simplifyPolyline(currentCoords, maxPoints: maxPointsPerSegment))
        }
        return segments
    }

    // MARK: - View / Camera Actions

    @discardableResult
    private func cycleMetric(by delta: Int) -> Bool {
        let metrics = availableMetrics
        guard let nextMetric = TelemetryMetric.cycled(from: selectedMetric, in: metrics, by: delta) else {
            return false
        }
        if !isEditingTrack && !showTelemetryChart {
            showTelemetryChart = true
        }
        selectedMetric = nextMetric
        scrubbedSample = nil
        return true
    }

    @discardableResult
    private func selectMetric(at index: Int) -> Bool {
        let metrics = availableMetrics
        guard metrics.indices.contains(index) else { return false }
        return selectMetric(metrics[index])
    }

    @discardableResult
    private func selectMetric(_ metric: TelemetryMetric) -> Bool {
        guard availableMetrics.contains(metric) else { return false }
        if !isEditingTrack && !showTelemetryChart {
            showTelemetryChart = true
        }
        selectedMetric = metric
        scrubbedSample = nil
        return true
    }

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

// MARK: - Keyboard Handler (Metric Switching & Edit Mode)

private struct TrackKeyboardHandler: ViewModifier {
    let isEditModeEnabled: Bool
    let onCycleMetric: (Int) -> Bool
    let onSelectMetricIndex: (Int) -> Bool
    let onStep: (Int) -> Void
    let onDelete: () -> Void
    let onSetIn: () -> Void
    let onSetOut: () -> Void
    let onPreviousSpike: () -> Void
    let onNextSpike: () -> Void
    let onClearRange: () -> Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.background {
            MacTrackKeyMonitorView(
                isEditModeEnabled: isEditModeEnabled,
                onCycleMetric: onCycleMetric,
                onSelectMetricIndex: onSelectMetricIndex,
                onStep: onStep,
                onDelete: onDelete,
                onSetIn: onSetIn,
                onSetOut: onSetOut,
                onPreviousSpike: onPreviousSpike,
                onNextSpike: onNextSpike,
                onClearRange: onClearRange
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #else
        content
            .onKeyPress { press in
                let mods = press.modifiers
                let lower = press.characters.lowercased()

                // Metric switching works in both viewing and editing modes
                if lower == "m" {
                    if mods.isEmpty && onCycleMetric(1) {
                        return .handled
                    } else if mods == .shift && onCycleMetric(-1) {
                        return .handled
                    }
                } else if mods.isEmpty, let digit = Int(lower), (1...6).contains(digit) {
                    if onSelectMetricIndex(digit - 1) {
                        return .handled
                    }
                }

                guard isEditModeEnabled else { return .ignored }
                switch press.key {
                case .leftArrow:
                    if mods == .option {
                        onPreviousSpike()
                        return .handled
                    } else if mods == .shift {
                        onStep(-10)
                        return .handled
                    } else if mods.isEmpty {
                        onStep(-1)
                        return .handled
                    }
                case .rightArrow:
                    if mods == .option {
                        onNextSpike()
                        return .handled
                    } else if mods == .shift {
                        onStep(10)
                        return .handled
                    } else if mods.isEmpty {
                        onStep(1)
                        return .handled
                    }
                case .delete, .deleteForward:
                    if mods.isEmpty {
                        onDelete()
                        return .handled
                    }
                case .escape:
                    if mods.isEmpty && onClearRange() {
                        return .handled
                    }
                default:
                    if mods.isEmpty {
                        switch lower {
                        case "i":
                            onSetIn()
                            return .handled
                        case "o":
                            onSetOut()
                            return .handled
                        default:
                            break
                        }
                    }
                }
                return .ignored
            }
        #endif
    }
}

#if os(macOS)
private struct MacTrackKeyMonitorView: NSViewRepresentable {
    let isEditModeEnabled: Bool
    let onCycleMetric: (Int) -> Bool
    let onSelectMetricIndex: (Int) -> Bool
    let onStep: (Int) -> Void
    let onDelete: () -> Void
    let onSetIn: () -> Void
    let onSetOut: () -> Void
    let onPreviousSpike: () -> Void
    let onNextSpike: () -> Void
    let onClearRange: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.anchorView = view
        updateCoordinator(context.coordinator)
        context.coordinator.startMonitoring()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.anchorView = nsView
        updateCoordinator(context.coordinator)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    private func updateCoordinator(_ coordinator: Coordinator) {
        coordinator.isEditModeEnabled = isEditModeEnabled
        coordinator.onCycleMetric = onCycleMetric
        coordinator.onSelectMetricIndex = onSelectMetricIndex
        coordinator.onStep = onStep
        coordinator.onDelete = onDelete
        coordinator.onSetIn = onSetIn
        coordinator.onSetOut = onSetOut
        coordinator.onPreviousSpike = onPreviousSpike
        coordinator.onNextSpike = onNextSpike
        coordinator.onClearRange = onClearRange
    }

    final class Coordinator {
        weak var anchorView: NSView?
        var isEditModeEnabled: Bool = false
        var onCycleMetric: (Int) -> Bool = { _ in false }
        var onSelectMetricIndex: (Int) -> Bool = { _ in false }
        var onStep: (Int) -> Void = { _ in }
        var onDelete: () -> Void = {}
        var onSetIn: () -> Void = {}
        var onSetOut: () -> Void = {}
        var onPreviousSpike: () -> Void = {}
        var onNextSpike: () -> Void = {}
        var onClearRange: () -> Bool = { false }

        private var monitorToken: Any?

        func startMonitoring() {
            guard monitorToken == nil else { return }
            monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        func stopMonitoring() {
            if let token = monitorToken {
                NSEvent.removeMonitor(token)
                monitorToken = nil
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard let hostWindow = anchorView?.window,
                  event.window === hostWindow,
                  hostWindow.isKeyWindow,
                  hostWindow.attachedSheet == nil else {
                return event
            }

            // Do not hijack keys while editing text in a field or text view
            if hostWindow.firstResponder is NSTextView || hostWindow.firstResponder is NSText {
                return event
            }

            let mods = event.modifierFlags.intersection([.shift, .control, .option, .command])

            // Metric switching works in both viewing and editing modes
            if let ch = event.charactersIgnoringModifiers?.lowercased() {
                if ch == "m" {
                    if mods.isEmpty {
                        if onCycleMetric(1) { return nil }
                    } else if mods == .shift {
                        if onCycleMetric(-1) { return nil }
                    }
                } else if mods.isEmpty, let digit = Int(ch), (1...6).contains(digit) {
                    if onSelectMetricIndex(digit - 1) { return nil }
                }
            }

            guard isEditModeEnabled else {
                return event
            }

            switch event.keyCode {
            case 123: // Left Arrow
                if mods.isEmpty {
                    onStep(-1)
                    return nil
                } else if mods == .shift {
                    onStep(-10)
                    return nil
                } else if mods == .option {
                    onPreviousSpike()
                    return nil
                }
            case 124: // Right Arrow
                if mods.isEmpty {
                    onStep(1)
                    return nil
                } else if mods == .shift {
                    onStep(10)
                    return nil
                } else if mods == .option {
                    onNextSpike()
                    return nil
                }
            case 51, 117: // Delete / Forward Delete
                if mods.isEmpty {
                    onDelete()
                    return nil
                }
            case 53: // Escape
                if mods.isEmpty && onClearRange() {
                    return nil
                }
            default:
                if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased() {
                    if ch == "i" {
                        onSetIn()
                        return nil
                    } else if ch == "o" {
                        onSetOut()
                        return nil
                    }
                }
            }

            return event
        }
    }
}
#endif

#Preview {
    @Previewable @State var sample = TrackFileDocument.previewSample
    ContentView(document: $sample)
}
