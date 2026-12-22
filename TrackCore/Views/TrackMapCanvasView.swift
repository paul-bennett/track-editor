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

public struct TrackMapCanvasView: View {
    public let geometry: PreparedMapGeometry
    public let basemapStyle: BasemapStyle
    public let scrubbedCoordinate: TrackCoordinate?
    @Binding public var cameraPosition: MapCameraPosition
    @Binding public var selectedWaypointID: UUID?

    public init(
        geometry: PreparedMapGeometry,
        basemapStyle: BasemapStyle = .standard,
        scrubbedCoordinate: TrackCoordinate? = nil,
        cameraPosition: Binding<MapCameraPosition>,
        selectedWaypointID: Binding<UUID?> = .constant(nil)
    ) {
        self.geometry = geometry
        self.basemapStyle = basemapStyle
        self.scrubbedCoordinate = scrubbedCoordinate
        self._cameraPosition = cameraPosition
        self._selectedWaypointID = selectedWaypointID
    }

    public var body: some View {
        Map(position: $cameraPosition, selection: $selectedWaypointID) {
            // Solid color-coded polylines for Tracks
            ForEach(geometry.tracks) { track in
                let color = TrackColorPalette.color(for: track.colorIndex)
                ForEach(Array(track.segments.enumerated()), id: \.offset) { _, coords in
                    if coords.count >= 2 {
                        MapPolyline(coordinates: coords.map(\.clCoordinate))
                            .stroke(
                                color,
                                style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                            )
                    }
                }
            }

            // Dashed color-coded polylines for Routes
            ForEach(geometry.routes) { route in
                let color = TrackColorPalette.routeColor(for: route.colorIndex)
                if route.coordinates.count >= 2 {
                    MapPolyline(coordinates: route.coordinates.map(\.clCoordinate))
                        .stroke(
                            color,
                            style: StrokeStyle(
                                lineWidth: 3.5,
                                lineCap: .round,
                                lineJoin: .round,
                                dash: [8, 6]
                            )
                        )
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

            // Live telemetry chart scrubber indicator
            if let scrubbed = scrubbedCoordinate {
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
