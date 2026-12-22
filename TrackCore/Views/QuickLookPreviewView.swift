//
//  QuickLookPreviewView.swift
//  TrackCore
//

import MapKit
import Network
import SwiftUI

/// Monitors network reachability for automatic offline fallback in Quick Look previews.
@MainActor
@Observable
public final class NetworkReachabilityObserver {
    public private(set) var isOnline: Bool = true
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "TrackCore.NetworkReachability")

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                self?.isOnline = online
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

/// SwiftUI view wrapping `OfflineRouteRenderer` for instant zero-network vector route rendering.
public struct OfflineRouteCanvasView: View {
    public let document: TrackDocumentModel
    @Environment(\.colorScheme) private var colorScheme

    public init(document: TrackDocumentModel) {
        self.document = document
    }

    public var body: some View {
        Canvas { context, size in
            context.withCGContext { cgContext in
                // Flip SwiftUI top-left origin into standard CoreGraphics bottom-left origin
                cgContext.translateBy(x: 0, y: size.height)
                cgContext.scaleBy(x: 1.0, y: -1.0)

                let style = OfflineRouteRenderer.Style(
                    darkAppearance: colorScheme == .dark,
                    showGrid: true,
                    showStartFinish: true,
                    paddingFraction: 0.12
                )
                OfflineRouteRenderer.draw(document: document, in: cgContext, size: size, style: style)
            }
        }
    }
}

/// Shared Quick Look Preview view hosted inside macOS (`NSHostingController`) and iOS (`UIHostingController`)
/// Quick Look Preview extensions.
public struct QuickLookPreviewView: View {
    public let document: TrackDocumentModel
    private let geometry: PreparedMapGeometry
    private let stats: TrackStatistics

    @State private var cameraPosition: MapCameraPosition
    @State private var selectedWaypointID: UUID?
    @State private var preferOfflineVector: Bool = false
    @State private var reachability = NetworkReachabilityObserver()

    public init(document: TrackDocumentModel) {
        self.document = document
        let prepared = PreparedMapGeometry(document: document, maxPointsPerPolyline: 1500)
        self.geometry = prepared
        self.stats = TrackAnalytics.statistics(for: document)

        if let bounds = prepared.bounds {
            self._cameraPosition = State(initialValue: .region(bounds.coordinateRegion(paddingFactor: 1.3)))
        } else {
            self._cameraPosition = State(initialValue: .automatic)
        }
    }

    private var shouldShowInteractiveMap: Bool {
        document.hasGPSData && reachability.isOnline && !preferOfflineVector
    }

    private var pointCount: Int {
        stats.pointCount > 0 ? stats.pointCount : document.waypoints.count
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if shouldShowInteractiveMap {
                TrackMapCanvasView(
                    geometry: geometry,
                    basemapStyle: .standard,
                    cameraPosition: $cameraPosition,
                    selectedWaypointID: $selectedWaypointID
                )
            } else {
                OfflineRouteCanvasView(document: document)
            }

            // Top-right compact controls (Recenter & Map/Vector toggle)
            VStack {
                HStack {
                    if !document.warnings.isEmpty {
                        Label("Partial Data", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(.orange)
                    }

                    Spacer()

                    if document.hasGPSData {
                        HStack(spacing: 6) {
                            if shouldShowInteractiveMap, let bounds = geometry.bounds {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        cameraPosition = .region(bounds.coordinateRegion(paddingFactor: 1.3))
                                    }
                                } label: {
                                    Image(systemName: "scope")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .background(.ultraThinMaterial, in: Circle())
                                .help("Fit Track to View")
                            }

                            if reachability.isOnline {
                                Button {
                                    preferOfflineVector.toggle()
                                } label: {
                                    Image(systemName: preferOfflineVector ? "map" : "scribble.variable")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .background(.ultraThinMaterial, in: Circle())
                                .help(preferOfflineVector ? "Show Apple Maps" : "Show Vector Preview")
                            }
                        }
                    }
                }
                .padding(12)
                Spacer()
            }

            // Bottom translucent stats pill
            compactStatsPill
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
        }
    }

    private var compactStatsPill: some View {
        HStack(spacing: 14) {
            Text(document.format == .gpx ? "GPX" : "FIT")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.2), in: Capsule())
                .foregroundStyle(Color.accentColor)

            if let distance = stats.totalDistance {
                statItem(icon: "point.topleft.down.to.point.bottomright.curvepath", value: TrackFormatter.distance(distance))
            }

            if let gain = stats.elevationGain, gain > 0 {
                statItem(icon: "arrow.up.right", value: TrackFormatter.elevation(gain))
            }

            if let duration = stats.movingDuration ?? stats.elapsedDuration, duration > 0 {
                statItem(icon: "clock", value: TrackFormatter.compactDuration(duration))
            }

            if pointCount > 0 {
                statItem(
                    icon: "point.3.connected.trianglepath.dotted",
                    value: pointCount == 1 ? "1 pt" : "\(pointCount.formatted()) pts"
                )
            }

            if !document.hasGPSData {
                Text("Indoor / No GPS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    private func statItem(icon: String, value: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
        }
    }
}

#Preview("Quick Look Preview") {
    let startDate = Date(timeIntervalSince1970: 1_700_000_000)
    let samplePoints: [TrackPoint] = (0..<120).map { index in
        let t = Double(index) / 119.0
        let lat = 37.765 + t * 0.032 + sin(t * .pi * 3) * 0.004
        let lon = -122.495 + t * 0.048 + cos(t * .pi * 2) * 0.005
        let ele = 45.0 + sin(t * .pi) * 185.0
        return TrackPoint(
            coordinate: TrackCoordinate(latitude: lat, longitude: lon),
            elevation: ele,
            timestamp: startDate.addingTimeInterval(Double(index) * 15)
        )
    }
    let sampleDocument = TrackDocumentModel(
        format: .gpx,
        fileName: "Morning_Loop.gpx",
        tracks: [Track(name: "Morning Loop", segments: [TrackSegment(points: samplePoints)])]
    )
    QuickLookPreviewView(document: sampleDocument)
        .frame(width: 720, height: 480)
}
