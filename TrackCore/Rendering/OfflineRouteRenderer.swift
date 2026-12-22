//
//  OfflineRouteRenderer.swift
//  TrackCore
//

import CoreGraphics
import Foundation

/// Fast, headless, zero-network CoreGraphics renderer for Quick Look Thumbnails
/// and offline Quick Look Preview fallback.
public enum OfflineRouteRenderer {
    /// Consistent palette shared between CoreGraphics vector rendering and SwiftUI Map polylines.
    public static let trackColorRGB: [(r: CGFloat, g: CGFloat, b: CGFloat)] = [
        (0.06, 0.48, 0.96), // Vibrant Blue
        (0.95, 0.36, 0.18), // Trail Orange
        (0.56, 0.27, 0.88), // Alpine Purple
        (0.05, 0.67, 0.56), // Forest Teal
        (0.89, 0.22, 0.48), // Crimson Rose
        (0.84, 0.62, 0.08)  // Amber Gold
    ]

    public struct Style: Sendable {
        public var darkAppearance: Bool
        public var showGrid: Bool
        public var showStartFinish: Bool
        public var showFormatBadge: Bool
        public var paddingFraction: CGFloat

        public init(
            darkAppearance: Bool = false,
            showGrid: Bool = true,
            showStartFinish: Bool = true,
            showFormatBadge: Bool = false,
            paddingFraction: CGFloat = 0.14
        ) {
            self.darkAppearance = darkAppearance
            self.showGrid = showGrid
            self.showStartFinish = showStartFinish
            self.showFormatBadge = showFormatBadge
            self.paddingFraction = paddingFraction
        }
    }

    /// Renders a `TrackDocumentModel` into a CoreGraphics context using standard CG bottom-left origin.
    public static func draw(
        document: TrackDocumentModel,
        in context: CGContext,
        size: CGSize,
        style: Style = Style()
    ) {
        guard size.width > 0, size.height > 0 else { return }

        context.saveGState()
        defer { context.restoreGState() }

        let rect = CGRect(origin: .zero, size: size)
        drawBackground(in: context, rect: rect, style: style)

        if document.hasGPSData {
            drawGPSGeometry(document: document, in: context, rect: rect, style: style)
        } else {
            drawIndoorTelemetryCard(document: document, in: context, rect: rect, style: style)
        }
    }

    // MARK: - Background & Subtle Topographic Grid

    private static func drawBackground(in context: CGContext, rect: CGRect, style: Style) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let topColor: CGColor
        let bottomColor: CGColor

        if style.darkAppearance {
            topColor = CGColor(colorSpace: colorSpace, components: [0.11, 0.13, 0.16, 1.0])!
            bottomColor = CGColor(colorSpace: colorSpace, components: [0.07, 0.09, 0.12, 1.0])!
        } else {
            topColor = CGColor(colorSpace: colorSpace, components: [0.95, 0.96, 0.93, 1.0])!
            bottomColor = CGColor(colorSpace: colorSpace, components: [0.89, 0.92, 0.87, 1.0])!
        }

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [topColor, bottomColor] as CFArray, locations: [0.0, 1.0]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        } else {
            context.setFillColor(topColor)
            context.fill(rect)
        }

        guard style.showGrid else { return }

        let gridStep = max(18.0, min(rect.width, rect.height) / 7.0)
        let gridColor = style.darkAppearance
            ? CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.06])!
            : CGColor(colorSpace: colorSpace, components: [0.22, 0.30, 0.24, 0.08])!

        context.setStrokeColor(gridColor)
        context.setLineWidth(max(0.5, min(rect.width, rect.height) / 320.0))

        var x = gridStep
        while x < rect.width {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: rect.height))
            x += gridStep
        }
        var y = gridStep
        while y < rect.height {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: rect.width, y: y))
            y += gridStep
        }
        context.strokePath()
    }

    // MARK: - GPS Route & Track Rendering (Web Mercator)

    private static func mercatorPoint(_ coord: TrackCoordinate) -> CGPoint {
        let clampedLat = max(-85.05112878, min(85.05112878, coord.latitude))
        let x = (coord.longitude + 180.0) / 360.0
        let latRad = clampedLat * .pi / 180.0
        // North is larger y in standard CG bottom-left coordinates
        let mercN = log(tan(.pi / 4.0 + latRad / 2.0))
        let y = 0.5 + mercN / (2.0 * .pi)
        return CGPoint(x: x, y: y)
    }

    private static func drawGPSGeometry(
        document: TrackDocumentModel,
        in context: CGContext,
        rect: CGRect,
        style: Style
    ) {
        var allMercatorPoints: [CGPoint] = []
        for track in document.tracks {
            for seg in track.segments {
                let simplified = TrackAnalytics.simplifyPolyline(seg.coordinates, maxPoints: 1200)
                allMercatorPoints.append(contentsOf: simplified.map(mercatorPoint))
            }
        }
        for route in document.routes {
            let simplified = TrackAnalytics.simplifyPolyline(route.coordinates, maxPoints: 1200)
            allMercatorPoints.append(contentsOf: simplified.map(mercatorPoint))
        }
        for wp in document.waypoints {
            allMercatorPoints.append(mercatorPoint(wp.coordinate))
        }

        guard !allMercatorPoints.isEmpty else { return }

        var minX = allMercatorPoints[0].x
        var maxX = minX
        var minY = allMercatorPoints[0].y
        var maxY = minY
        for p in allMercatorPoints {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }

        let inset = min(rect.width, rect.height) * style.paddingFraction
        let drawRect = rect.insetBy(dx: inset, dy: inset)
        let spanX = max(maxX - minX, 1e-7)
        let spanY = max(maxY - minY, 1e-7)
        let scale = min(drawRect.width / spanX, drawRect.height / spanY)

        let projectedWidth = spanX * scale
        let projectedHeight = spanY * scale
        let offsetX = drawRect.minX + (drawRect.width - projectedWidth) / 2.0
        let offsetY = drawRect.minY + (drawRect.height - projectedHeight) / 2.0

        func mapToCanvas(_ coord: TrackCoordinate) -> CGPoint {
            let m = mercatorPoint(coord)
            return CGPoint(
                x: offsetX + (m.x - minX) * scale,
                y: offsetY + (m.y - minY) * scale
            )
        }

        let baseLineWidth = max(2.0, min(rect.width, rect.height) * 0.022)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let casingColor = style.darkAppearance
            ? CGColor(colorSpace: colorSpace, components: [0.05, 0.06, 0.08, 0.85])!
            : CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.90])!

        context.setLineCap(.round)
        context.setLineJoin(.round)

        var firstStartPoint: CGPoint?
        var lastEndPoint: CGPoint?

        // Draw Routes (dashed)
        for route in document.routes {
            let coords = TrackAnalytics.simplifyPolyline(route.coordinates, maxPoints: 1000)
            guard coords.count >= 2 else { continue }
            let pts = coords.map(mapToCanvas)
            if firstStartPoint == nil { firstStartPoint = pts.first }
            lastEndPoint = pts.last

            let rgb = trackColorRGB[(route.colorIndex + 1) % trackColorRGB.count]
            let strokeColor = CGColor(colorSpace: colorSpace, components: [rgb.r, rgb.g, rgb.b, 0.92])!

            // White/dark casing
            context.setLineDash(phase: 0, lengths: [])
            context.setStrokeColor(casingColor)
            context.setLineWidth(baseLineWidth * 1.8)
            strokePolyline(pts, in: context)

            // Dashed colored stroke
            context.setLineDash(phase: 0, lengths: [baseLineWidth * 2.2, baseLineWidth * 1.6])
            context.setStrokeColor(strokeColor)
            context.setLineWidth(baseLineWidth * 0.95)
            strokePolyline(pts, in: context)
            context.setLineDash(phase: 0, lengths: [])
        }

        // Draw Tracks (solid)
        for track in document.tracks {
            let rgb = trackColorRGB[track.colorIndex % trackColorRGB.count]
            let strokeColor = CGColor(colorSpace: colorSpace, components: [rgb.r, rgb.g, rgb.b, 1.0])!

            for segment in track.segments {
                let coords = TrackAnalytics.simplifyPolyline(segment.coordinates, maxPoints: 1000)
                guard coords.count >= 2 else { continue }
                let pts = coords.map(mapToCanvas)
                if firstStartPoint == nil { firstStartPoint = pts.first }
                lastEndPoint = pts.last

                // Casing for crisp contrast
                context.setStrokeColor(casingColor)
                context.setLineWidth(baseLineWidth * 2.0)
                strokePolyline(pts, in: context)

                // Primary stroke
                context.setStrokeColor(strokeColor)
                context.setLineWidth(baseLineWidth)
                strokePolyline(pts, in: context)
            }
        }

        // Draw Waypoint dots
        let wpRadius = max(2.5, min(rect.width, rect.height) * 0.022)
        let wpFill = CGColor(colorSpace: colorSpace, components: [0.96, 0.52, 0.10, 1.0])!
        for wp in document.waypoints {
            let p = mapToCanvas(wp.coordinate)
            drawMarkerDot(at: p, radius: wpRadius, fill: wpFill, border: casingColor, in: context)
        }

        // Draw Start (Green) & Finish (Red) badges
        if style.showStartFinish {
            let markerRadius = max(3.2, min(rect.width, rect.height) * 0.032)
            let startColor = CGColor(colorSpace: colorSpace, components: [0.16, 0.74, 0.34, 1.0])!
            let finishColor = CGColor(colorSpace: colorSpace, components: [0.90, 0.22, 0.24, 1.0])!

            if let end = lastEndPoint {
                drawMarkerDot(at: end, radius: markerRadius, fill: finishColor, border: casingColor, in: context)
            }
            if let start = firstStartPoint {
                drawMarkerDot(at: start, radius: markerRadius, fill: startColor, border: casingColor, in: context)
            }
        }
    }

    // MARK: - Indoor / GPS-less Workout Sparkline Card

    private static func drawIndoorTelemetryCard(
        document: TrackDocumentModel,
        in context: CGContext,
        rect: CGRect,
        style: Style
    ) {
        let points = document.allTrackPoints
        let available = TrackAnalytics.availableMetrics(in: points)
        let chosenMetric: TelemetryMetric = available.first(where: { $0 == .power })
            ?? available.first(where: { $0 == .heartRate })
            ?? available.first(where: { $0 == .speed })
            ?? available.first(where: { $0 == .elevation })
            ?? .power

        let samples = TrackAnalytics.telemetrySeries(from: points, metric: chosenMetric, xAxis: .time, maxSamples: 120)
        guard samples.count >= 2 else { return }

        let inset = min(rect.width, rect.height) * 0.16
        let plotRect = rect.insetBy(dx: inset, dy: inset)
        let minX = samples.first!.xValue
        let maxX = max(samples.last!.xValue, minX + 1.0)
        let minY = samples.map(\.rawValue).min() ?? 0
        let maxY = max(samples.map(\.rawValue).max() ?? 1, minY + 1.0)

        let mapped: [CGPoint] = samples.map { s in
            let nx = CGFloat((s.xValue - minX) / (maxX - minX))
            let ny = CGFloat((s.rawValue - minY) / (maxY - minY))
            return CGPoint(
                x: plotRect.minX + nx * plotRect.width,
                y: plotRect.minY + ny * plotRect.height
            )
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let accent: (CGFloat, CGFloat, CGFloat) = (chosenMetric == .heartRate) ? (0.92, 0.22, 0.30) : (0.95, 0.52, 0.12)

        // Area fill under sparkline
        context.saveGState()
        context.beginPath()
        context.move(to: CGPoint(x: mapped[0].x, y: plotRect.minY))
        for p in mapped { context.addLine(to: p) }
        context.addLine(to: CGPoint(x: mapped.last!.x, y: plotRect.minY))
        context.closePath()
        context.setFillColor(CGColor(colorSpace: colorSpace, components: [accent.0, accent.1, accent.2, 0.22])!)
        context.fillPath()
        context.restoreGState()

        // Sparkline stroke
        let lineWidth = max(2.0, min(rect.width, rect.height) * 0.022)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(CGColor(colorSpace: colorSpace, components: [accent.0, accent.1, accent.2, 1.0])!)
        context.setLineWidth(lineWidth)
        strokePolyline(mapped, in: context)
    }

    // MARK: - Primitives

    private static func strokePolyline(_ points: [CGPoint], in context: CGContext) {
        guard points.count >= 2 else { return }
        context.beginPath()
        context.move(to: points[0])
        for i in 1..<points.count {
            context.addLine(to: points[i])
        }
        context.strokePath()
    }

    private static func drawMarkerDot(
        at point: CGPoint,
        radius: CGFloat,
        fill: CGColor,
        border: CGColor,
        in context: CGContext
    ) {
        let borderRadius = radius * 1.45
        context.setFillColor(border)
        context.fillEllipse(in: CGRect(x: point.x - borderRadius, y: point.y - borderRadius, width: borderRadius * 2, height: borderRadius * 2))
        context.setFillColor(fill)
        context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }
}
