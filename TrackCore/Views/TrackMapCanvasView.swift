//
//  TrackMapCanvasView.swift
//  TrackCore
//

import MapKit
import SwiftUI

public enum BasemapStyle: String, CaseIterable, Identifiable, Sendable {
    case standard
    case hybrid
    case imagery

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .hybrid: return "Hybrid"
        case .imagery: return "Imagery"
        }
    }

    public var systemImage: String {
        switch self {
        case .standard: return "map"
        case .hybrid: return "globe.americas.fill"
        case .imagery: return "photo"
        }
    }

    public var mapStyle: MapStyle {
        switch self {
        case .standard: return .standard(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        case .imagery: return .imagery(elevation: .realistic)
        }
    }
}

public enum TrackColorPalette {
    public static func color(for index: Int) -> Color {
        let rgb = OfflineRouteRenderer.trackColorRGB[abs(index) % OfflineRouteRenderer.trackColorRGB.count]
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    public static func routeColor(for index: Int) -> Color {
        let rgb = OfflineRouteRenderer.trackColorRGB[(abs(index) + 1) % OfflineRouteRenderer.trackColorRGB.count]
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

/// Precomputed simplified render data so large tracks redraw smoothly during scrubbing & UI updates.
public struct PreparedMapGeometry: Sendable, Equatable {
    public struct RenderTrack: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let colorIndex: Int
        public let segments: [[TrackCoordinate]]
    }

    public struct RenderRoute: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let colorIndex: Int
        public let coordinates: [TrackCoordinate]
    }

    public let tracks: [RenderTrack]
    public let routes: [RenderRoute]
    public let waypoints: [Waypoint]
    public let startCoordinate: TrackCoordinate?
    public let finishCoordinate: TrackCoordinate?
    public let bounds: TrackBounds?

    public init(
        document: TrackDocumentModel,
        visibleTrackIDs: Set<UUID>? = nil,
        visibleRouteIDs: Set<UUID>? = nil,
        showWaypoints: Bool = true,
        maxPointsPerPolyline: Int = 2500
    ) {
        var renderTracks: [RenderTrack] = []
        var firstStart: TrackCoordinate?
        var lastFinish: TrackCoordinate?

        for track in document.tracks {
            if let visibleTrackIDs, !visibleTrackIDs.contains(track.id) { continue }
            var segCoords: [[TrackCoordinate]] = []
            for seg in track.segments {
                let raw = seg.coordinates
                guard !raw.isEmpty else { continue }
                if firstStart == nil { firstStart = raw.first }
                lastFinish = raw.last
                segCoords.append(TrackAnalytics.simplifyPolyline(raw, maxPoints: maxPointsPerPolyline))
            }
            if !segCoords.isEmpty {
                renderTracks.append(RenderTrack(id: track.id, colorIndex: track.colorIndex, segments: segCoords))
            }
        }

        var renderRoutes: [RenderRoute] = []
        for route in document.routes {
            if let visibleRouteIDs, !visibleRouteIDs.contains(route.id) { continue }
            let raw = route.coordinates
            guard !raw.isEmpty else { continue }
            if firstStart == nil { firstStart = raw.first }
            lastFinish = raw.last
            renderRoutes.append(
                RenderRoute(
                    id: route.id,
                    colorIndex: route.colorIndex,
                    coordinates: TrackAnalytics.simplifyPolyline(raw, maxPoints: maxPointsPerPolyline)
                )
            )
        }

        self.tracks = renderTracks
        self.routes = renderRoutes
        self.waypoints = showWaypoints ? document.waypoints : []
        self.startCoordinate = firstStart
        self.finishCoordinate = (lastFinish != firstStart) ? lastFinish : nil
        self.bounds = TrackAnalytics.bounds(
            for: document,
            visibleTrackIDs: visibleTrackIDs,
            visibleRouteIDs: visibleRouteIDs,
            includeWaypoints: showWaypoints
        )
    }
}

/// Overlay geometry rendered on top of `TrackMapCanvasView` while GPX Edit Mode is active.
public struct MapEditOverlay: Sendable, Equatable {
    public struct EditableVertex: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let flatIndex: Int
        public let coordinate: TrackCoordinate
        public let previousCoordinate: TrackCoordinate?
        public let nextCoordinate: TrackCoordinate?
        public let isSpike: Bool
        public let isInSelectedRange: Bool

        public init(
            id: UUID,
            flatIndex: Int,
            coordinate: TrackCoordinate,
            previousCoordinate: TrackCoordinate? = nil,
            nextCoordinate: TrackCoordinate? = nil,
            isSpike: Bool = false,
            isInSelectedRange: Bool = false
        ) {
            self.id = id
            self.flatIndex = flatIndex
            self.coordinate = coordinate
            self.previousCoordinate = previousCoordinate
            self.nextCoordinate = nextCoordinate
            self.isSpike = isSpike
            self.isInSelectedRange = isInSelectedRange
        }
    }

    public let activeVertex: EditableVertex?
    public let neighborVertices: [EditableVertex]
    public let localPolylineSegments: [[TrackCoordinate]]
    public let deletePreviewSegment: [TrackCoordinate]
    public let selectedRangeSegments: [[TrackCoordinate]]
    public let excludedRangeSegments: [[TrackCoordinate]]

    public init(
        activeVertex: EditableVertex? = nil,
        neighborVertices: [EditableVertex] = [],
        localPolylineSegments: [[TrackCoordinate]] = [],
        deletePreviewSegment: [TrackCoordinate] = [],
        selectedRangeSegments: [[TrackCoordinate]] = [],
        excludedRangeSegments: [[TrackCoordinate]] = []
    ) {
        self.activeVertex = activeVertex
        self.neighborVertices = neighborVertices
        self.localPolylineSegments = localPolylineSegments
        self.deletePreviewSegment = deletePreviewSegment
        self.selectedRangeSegments = selectedRangeSegments
        self.excludedRangeSegments = excludedRangeSegments
    }
}

public struct TrackMapCanvasView: View {
    public let geometry: PreparedMapGeometry
    public let basemapStyle: BasemapStyle
    public let scrubbedCoordinate: TrackCoordinate?
    public let editOverlay: MapEditOverlay?
    public let followActiveVertex: Bool
    public let onSelectVertex: ((Int) -> Void)?
    public let onMoveVertex: ((Int, TrackCoordinate) -> Void)?
    @Binding public var cameraPosition: MapCameraPosition
    @Binding public var selectedWaypointID: UUID?

    @State private var activeDrag: VertexDragState?
    @State private var currentCamera: MapCamera?
    @State private var currentRegion: MKCoordinateRegion?
    @State private var suppressNextFollow: Bool = false

    private static let dragActivationThreshold: CGFloat = 4.0
    private static let followCenterAreaFraction: CGFloat = 0.75

    private struct VertexDragState: Equatable {
        let vertex: MapEditOverlay.EditableVertex
        let originScreenPoint: CGPoint
        var currentScreenPoint: CGPoint
        var currentCoordinate: TrackCoordinate
        var hasMoved: Bool
    }

    public init(
        geometry: PreparedMapGeometry,
        basemapStyle: BasemapStyle = .standard,
        scrubbedCoordinate: TrackCoordinate? = nil,
        editOverlay: MapEditOverlay? = nil,
        followActiveVertex: Bool = false,
        onSelectVertex: ((Int) -> Void)? = nil,
        onMoveVertex: ((Int, TrackCoordinate) -> Void)? = nil,
        cameraPosition: Binding<MapCameraPosition>,
        selectedWaypointID: Binding<UUID?> = .constant(nil)
    ) {
        self.geometry = geometry
        self.basemapStyle = basemapStyle
        self.scrubbedCoordinate = scrubbedCoordinate
        self.editOverlay = editOverlay
        self.followActiveVertex = followActiveVertex
        self.onSelectVertex = onSelectVertex
        self.onMoveVertex = onMoveVertex
        self._cameraPosition = cameraPosition
        self._selectedWaypointID = selectedWaypointID
    }

    public var body: some View {
        GeometryReader { mapGeo in
            MapReader { proxy in
                ZStack {
                    Map(
                        position: $cameraPosition,
                        interactionModes: activeDrag == nil ? .all : [],
                        selection: $selectedWaypointID
                    ) {
                    // Solid color-coded polylines for Tracks
                    ForEach(geometry.tracks) { track in
                        let color = TrackColorPalette.color(for: track.colorIndex)
                        let isDimmed = editOverlay?.selectedRangeSegments.isEmpty == false
                        ForEach(Array(track.segments.enumerated()), id: \.offset) { _, coords in
                            if coords.count >= 2 {
                                MapPolyline(coordinates: coords.map(\.clCoordinate))
                                    .stroke(
                                        isDimmed ? color.opacity(0.35) : color,
                                        style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                                    )
                            }
                        }
                    }

                    // Dashed color-coded polylines for Routes
                    ForEach(geometry.routes) { route in
                        let color = TrackColorPalette.routeColor(for: route.colorIndex)
                        let isDimmed = editOverlay?.selectedRangeSegments.isEmpty == false
                        if route.coordinates.count >= 2 {
                            MapPolyline(coordinates: route.coordinates.map(\.clCoordinate))
                                .stroke(
                                    isDimmed ? color.opacity(0.35) : color,
                                    style: StrokeStyle(
                                        lineWidth: 3.5,
                                        lineCap: .round,
                                        lineJoin: .round,
                                        dash: [8, 6]
                                    )
                                )
                        }
                    }

                    // Edit Mode overlays: selected range, excluded preview, unsimplified local vertices & delete preview
                    if let editOverlay {
                        ForEach(Array(editOverlay.excludedRangeSegments.enumerated()), id: \.offset) { _, coords in
                            if coords.count >= 2 {
                                MapPolyline(coordinates: coords.map(\.clCoordinate))
                                    .stroke(
                                        Color.red.opacity(0.65),
                                        style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round, dash: [6, 5])
                                    )
                            }
                        }

                        ForEach(Array(editOverlay.selectedRangeSegments.enumerated()), id: \.offset) { _, coords in
                            if coords.count >= 2 {
                                MapPolyline(coordinates: coords.map(\.clCoordinate))
                                    .stroke(
                                        Color.accentColor,
                                        style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                                    )
                            }
                        }

                        ForEach(Array(editOverlay.localPolylineSegments.enumerated()), id: \.offset) { _, coords in
                            if coords.count >= 2 {
                                MapPolyline(coordinates: coords.map(\.clCoordinate))
                                    .stroke(
                                        Color.accentColor.opacity(0.85),
                                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                                    )
                            }
                        }

                        if activeDrag?.hasMoved != true, editOverlay.deletePreviewSegment.count == 2 {
                            MapPolyline(coordinates: editOverlay.deletePreviewSegment.map(\.clCoordinate))
                                .stroke(
                                    Color.green,
                                    style: StrokeStyle(lineWidth: 3.0, lineCap: .round, dash: [5, 4])
                                )
                        }

                        ForEach(editOverlay.neighborVertices) { vertex in
                            let isBeingDragged = activeDrag?.hasMoved == true && activeDrag?.vertex.id == vertex.id
                            Annotation("", coordinate: vertex.coordinate.clCoordinate, anchor: .center) {
                                neighborVertexDot(vertex: vertex, proxy: proxy)
                                    .opacity(isBeingDragged ? 0.001 : 1.0)
                            }
                        }

                        if let active = editOverlay.activeVertex {
                            let isBeingDragged = activeDrag?.hasMoved == true && activeDrag?.vertex.id == active.id
                            Annotation("", coordinate: active.coordinate.clCoordinate, anchor: .center) {
                                activeVertexDot(vertex: active, proxy: proxy)
                                    .opacity(isBeingDragged ? 0.001 : 1.0)
                            }
                        }
                    }

                    // Start badge
                    if let start = geometry.startCoordinate {
                        Annotation("Start", coordinate: start.clCoordinate, anchor: .center) {
                            StartFinishBadge(isStart: true)
                        }
                    }

                    // Finish badge
                    if let finish = geometry.finishCoordinate {
                        Annotation("Finish", coordinate: finish.clCoordinate, anchor: .center) {
                            StartFinishBadge(isStart: false)
                        }
                    }

                    // Interactive Waypoint Markers
                    ForEach(geometry.waypoints) { waypoint in
                        Marker(
                            waypoint.displayName,
                            systemImage: waypointSystemImage(for: waypoint),
                            coordinate: waypoint.coordinate.clCoordinate
                        )
                        .tint(.orange)
                        .tag(waypoint.id)
                    }

                    // Live telemetry chart scrubber indicator (when not in Edit Mode)
                    if editOverlay == nil, let scrubbed = scrubbedCoordinate {
                        Annotation("", coordinate: scrubbed.clCoordinate, anchor: .center) {
                            ZStack {
                                Circle()
                                    .fill(Color.accentColor.opacity(0.28))
                                    .frame(width: 28, height: 28)
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 15, height: 15)
                                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 9, height: 9)
                            }
                        }
                    }
                }
                    .mapStyle(basemapStyle.mapStyle)
                    .mapControls {
                        MapCompass()
                        MapScaleView()
                        #if !os(visionOS)
                        MapPitchToggle()
                        #endif
                    }
                    .onMapCameraChange(frequency: .continuous) { context in
                        currentCamera = context.camera
                        currentRegion = context.region
                    }

                    // 60fps screen-space rubber-band preview while dragging a vertex
                    if let drag = activeDrag, drag.hasMoved {
                        vertexDragPreviewOverlay(drag: drag, proxy: proxy)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: editOverlay == nil) { _, isNil in
                    if isNil {
                        activeDrag = nil
                    }
                }
                .onChange(of: editOverlay?.activeVertex?.coordinate) { _, newCoordinate in
                    if suppressNextFollow {
                        suppressNextFollow = false
                        return
                    }
                    if let newCoordinate {
                        followActiveVertexIfNeeded(
                            coordinate: newCoordinate,
                            proxy: proxy,
                            mapSize: mapGeo.size
                        )
                    }
                }
                .onChange(of: followActiveVertex) { _, isFollowing in
                    if isFollowing, let coord = editOverlay?.activeVertex?.coordinate {
                        followActiveVertexIfNeeded(
                            coordinate: coord,
                            proxy: proxy,
                            mapSize: mapGeo.size
                        )
                    }
                }
            }
        }
    }

    /// Smoothly pans the map only if `coordinate` lies outside the center 75% safe zone,
    /// preserving the user's current zoom distance, heading, and pitch.
    private func followActiveVertexIfNeeded(
        coordinate: TrackCoordinate,
        proxy: MapProxy,
        mapSize: CGSize
    ) {
        guard followActiveVertex,
              activeDrag == nil,
              mapSize.width > 1,
              mapSize.height > 1 else { return }

        let safeWidth = mapSize.width * Self.followCenterAreaFraction
        let safeHeight = mapSize.height * Self.followCenterAreaFraction
        let safeRect = CGRect(
            x: (mapSize.width - safeWidth) * 0.5,
            y: (mapSize.height - safeHeight) * 0.5,
            width: safeWidth,
            height: safeHeight
        )

        if let screenPoint = proxy.convert(coordinate.clCoordinate, to: .local),
           safeRect.contains(screenPoint) {
            return
        }

        if var camera = currentCamera {
            camera.centerCoordinate = coordinate.clCoordinate
            withAnimation(.easeInOut(duration: 0.4)) {
                cameraPosition = .camera(camera)
            }
        } else {
            let span = currentRegion?.span ?? MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)
            withAnimation(.easeInOut(duration: 0.4)) {
                cameraPosition = .region(MKCoordinateRegion(center: coordinate.clCoordinate, span: span))
            }
        }
    }

    @ViewBuilder
    private func neighborVertexDot(vertex: MapEditOverlay.EditableVertex, proxy: MapProxy) -> some View {
        let visual = Circle()
            .fill(vertex.isSpike ? Color.orange : (vertex.isInSelectedRange ? Color.accentColor : Color.white))
            .frame(width: vertex.isSpike ? 11 : 8, height: vertex.isSpike ? 11 : 8)
            .overlay(
                Circle()
                    .stroke(vertex.isSpike ? Color.white : Color.accentColor, lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
            .padding(6)
            .contentShape(Circle())

        if onMoveVertex != nil {
            visual
                .highPriorityGesture(vertexDragGesture(for: vertex, proxy: proxy))
                .help("Click to select or drag to move Point #\(vertex.flatIndex + 1)")
        } else {
            Button {
                onSelectVertex?(vertex.flatIndex)
            } label: {
                visual
            }
            .buttonStyle(.plain)
            .help("Select Point #\(vertex.flatIndex + 1)")
        }
    }

    @ViewBuilder
    private func activeVertexDot(vertex: MapEditOverlay.EditableVertex, proxy: MapProxy) -> some View {
        let visual = ZStack {
            Circle()
                .fill((vertex.isSpike ? Color.orange : Color.accentColor).opacity(0.28))
                .frame(width: 30, height: 30)
            Circle()
                .fill(Color.white)
                .frame(width: 16, height: 16)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            Circle()
                .fill(vertex.isSpike ? Color.orange : Color.accentColor)
                .frame(width: 10, height: 10)
        }
        .contentShape(Circle())

        if onMoveVertex != nil {
            visual
                .highPriorityGesture(vertexDragGesture(for: vertex, proxy: proxy))
                .help("Drag to move Point #\(vertex.flatIndex + 1)")
        } else {
            visual
        }
    }

    private func vertexDragGesture(
        for vertex: MapEditOverlay.EditableVertex,
        proxy: MapProxy
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let origin: CGPoint
                if let existing = activeDrag, existing.vertex.id == vertex.id {
                    origin = existing.originScreenPoint
                } else if let converted = proxy.convert(vertex.coordinate.clCoordinate, to: .local) {
                    origin = converted
                } else {
                    return
                }

                let travel = hypot(value.translation.width, value.translation.height)
                let moved = (activeDrag?.hasMoved ?? false) || travel >= Self.dragActivationThreshold
                let currentPoint = CGPoint(
                    x: origin.x + value.translation.width,
                    y: origin.y + value.translation.height
                )

                let coord: TrackCoordinate
                if let cl = proxy.convert(currentPoint, from: .local) {
                    coord = TrackCoordinate(latitude: cl.latitude, longitude: cl.longitude)
                } else {
                    coord = activeDrag?.currentCoordinate ?? vertex.coordinate
                }

                activeDrag = VertexDragState(
                    vertex: vertex,
                    originScreenPoint: origin,
                    currentScreenPoint: currentPoint,
                    currentCoordinate: coord,
                    hasMoved: moved
                )
            }
            .onEnded { value in
                let wasDrag = activeDrag?.hasMoved ?? false
                if wasDrag, let existing = activeDrag {
                    if followActiveVertex {
                        suppressNextFollow = true
                    }
                    let finalPoint = CGPoint(
                        x: existing.originScreenPoint.x + value.translation.width,
                        y: existing.originScreenPoint.y + value.translation.height
                    )
                    if let cl = proxy.convert(finalPoint, from: .local) {
                        let newCoord = TrackCoordinate(latitude: cl.latitude, longitude: cl.longitude)
                        onMoveVertex?(vertex.flatIndex, newCoord)
                    } else {
                        onMoveVertex?(vertex.flatIndex, existing.currentCoordinate)
                    }
                } else {
                    onSelectVertex?(vertex.flatIndex)
                }
                activeDrag = nil
            }
    }

    private func vertexDragPreviewOverlay(drag: VertexDragState, proxy: MapProxy) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    let targetPt = drag.currentScreenPoint
                    let prevPt = drag.vertex.previousCoordinate.flatMap {
                        proxy.convert($0.clCoordinate, to: .local)
                    }
                    let nextPt = drag.vertex.nextCoordinate.flatMap {
                        proxy.convert($0.clCoordinate, to: .local)
                    }

                    var rubberBand = Path()
                    if let prevPt {
                        rubberBand.move(to: prevPt)
                        rubberBand.addLine(to: targetPt)
                    }
                    if let nextPt {
                        rubberBand.move(to: targetPt)
                        rubberBand.addLine(to: nextPt)
                    }

                    if !rubberBand.isEmpty {
                        // Crisp white casing for visibility on hybrid/satellite imagery
                        context.stroke(
                            rubberBand,
                            with: .color(.white.opacity(0.85)),
                            style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                        )
                        context.stroke(
                            rubberBand,
                            with: .color(.accentColor),
                            style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round, dash: [7, 5])
                        )
                    }
                }

                // Elevated live drag handle
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.25))
                        .frame(width: 38, height: 38)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 20, height: 20)
                        .shadow(color: .black.opacity(0.42), radius: 5, y: 2)
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 12, height: 12)
                }
                .position(drag.currentScreenPoint)

                // Floating coordinate HUD above cursor
                let labelY = max(24, drag.currentScreenPoint.y - 34)
                let labelX = max(84, min(geo.size.width - 84, drag.currentScreenPoint.x))
                Text(
                    String(
                        format: "%.5f, %.5f",
                        drag.currentCoordinate.latitude,
                        drag.currentCoordinate.longitude
                    )
                )
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.accentColor.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                .position(x: labelX, y: labelY)
            }
        }
    }

    private func waypointSystemImage(for waypoint: Waypoint) -> String {
        let hint = (waypoint.symbol ?? waypoint.type ?? "").lowercased()
        if hint.contains("summit") || hint.contains("peak") || hint.contains("mountain") {
            return "mountain.2.fill"
        } else if hint.contains("water") || hint.contains("drink") {
            return "drop.fill"
        } else if hint.contains("food") || hint.contains("restaurant") || hint.contains("cafe") {
            return "fork.knife"
        } else if hint.contains("camp") || hint.contains("tent") {
            return "tent.fill"
        } else if hint.contains("danger") || hint.contains("caution") {
            return "exclamationmark.triangle.fill"
        } else if hint.contains("left") {
            return "arrow.turn.up.left"
        } else if hint.contains("right") {
            return "arrow.turn.up.right"
        } else if hint.contains("parking") {
            return "parkingsign"
        }
        return "mappin"
    }
}

private struct StartFinishBadge: View {
    let isStart: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(.white)
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            Circle()
                .fill(isStart ? Color.green : Color.red)
                .frame(width: 18, height: 18)
            Image(systemName: isStart ? "play.fill" : "flag.checkered")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
        }
        .accessibilityLabel(isStart ? "Start" : "Finish")
    }
}
