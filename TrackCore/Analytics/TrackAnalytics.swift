//
//  TrackAnalytics.swift
//  TrackCore
//

import CoreLocation
import Foundation
import MapKit

// MARK: - Unit Preferences & Formatting

public enum UnitPreference: String, CaseIterable, Identifiable, Sendable {
    case system
    case metric
    case imperial

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .metric: return "Metric"
        case .imperial: return "Imperial"
        }
    }

    public func usesMetric(locale: Locale = .current) -> Bool {
        switch self {
        case .metric: return true
        case .imperial: return false
        case .system: return locale.measurementSystem == .metric
        }
    }
}

public enum TrackFormatter {
    public static func distance(_ meters: Double, units: UnitPreference = .system) -> String {
        let metric = units.usesMetric()
        if metric {
            if meters < 1000 {
                return "\(Int(meters.rounded())) m"
            }
            return String(format: "%.2f km", meters / 1000.0)
        } else {
            let miles = meters / 1609.344
            if miles < 0.2 {
                let feet = meters * 3.28084
                return "\(Int(feet.rounded())) ft"
            }
            return String(format: "%.2f mi", miles)
        }
    }

    public static func distanceAxisValue(_ meters: Double, units: UnitPreference = .system) -> Double {
        units.usesMetric() ? (meters / 1000.0) : (meters / 1609.344)
    }

    public static func distanceAxisUnitLabel(units: UnitPreference = .system) -> String {
        units.usesMetric() ? "km" : "mi"
    }

    public static func elevation(_ meters: Double, units: UnitPreference = .system) -> String {
        if units.usesMetric() {
            return "\(Int(meters.rounded())) m"
        } else {
            let feet = meters * 3.28084
            return "\(Int(feet.rounded())) ft"
        }
    }

    public static func elevationAxisValue(_ meters: Double, units: UnitPreference = .system) -> Double {
        units.usesMetric() ? meters : (meters * 3.28084)
    }

    public static func elevationUnitLabel(units: UnitPreference = .system) -> String {
        units.usesMetric() ? "m" : "ft"
    }

    public static func speed(_ metersPerSecond: Double, units: UnitPreference = .system) -> String {
        if units.usesMetric() {
            return String(format: "%.1f km/h", metersPerSecond * 3.6)
        } else {
            return String(format: "%.1f mph", metersPerSecond * 2.23693629)
        }
    }

    public static func speedAxisValue(_ metersPerSecond: Double, units: UnitPreference = .system) -> Double {
        units.usesMetric() ? (metersPerSecond * 3.6) : (metersPerSecond * 2.23693629)
    }

    public static func speedUnitLabel(units: UnitPreference = .system) -> String {
        units.usesMetric() ? "km/h" : "mph"
    }

    public static func temperature(_ celsius: Double, units: UnitPreference = .system) -> String {
        if units.usesMetric() {
            return String(format: "%.1f °C", celsius)
        } else {
            let f = celsius * 9.0 / 5.0 + 32.0
            return String(format: "%.1f °F", f)
        }
    }

    public static func temperatureAxisValue(_ celsius: Double, units: UnitPreference = .system) -> Double {
        units.usesMetric() ? celsius : (celsius * 9.0 / 5.0 + 32.0)
    }

    public static func temperatureUnitLabel(units: UnitPreference = .system) -> String {
        units.usesMetric() ? "°C" : "°F"
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    public static func compactDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else if minutes > 0 {
            return "\(minutes)m"
        } else {
            return "\(total)s"
        }
    }
}

// MARK: - Statistics & Bounds

public enum StatisticsSource: String, Sendable, Equatable {
    case deviceSession
    case computedFromPoints

    public var badgeTitle: String {
        switch self {
        case .deviceSession: return "Device Summary"
        case .computedFromPoints: return "Computed"
        }
    }
}

public struct TrackStatistics: Sendable, Equatable {
    public var source: StatisticsSource
    public var totalDistance: Double?          // meters
    public var elapsedDuration: TimeInterval?  // seconds
    public var movingDuration: TimeInterval?   // seconds
    public var elevationGain: Double?          // meters
    public var elevationLoss: Double?          // meters
    public var minElevation: Double?           // meters
    public var maxElevation: Double?           // meters
    public var averageSpeed: Double?           // m/s
    public var maxSpeed: Double?               // m/s
    public var averageHeartRate: Int?          // bpm
    public var maxHeartRate: Int?              // bpm
    public var averageCadence: Int?            // rpm
    public var averagePower: Int?              // watts
    public var maxPower: Int?                  // watts
    public var minTemperature: Double?         // °C
    public var maxTemperature: Double?         // °C
    public var totalCalories: Int?
    public var pointCount: Int

    public init(
        source: StatisticsSource = .computedFromPoints,
        totalDistance: Double? = nil,
        elapsedDuration: TimeInterval? = nil,
        movingDuration: TimeInterval? = nil,
        elevationGain: Double? = nil,
        elevationLoss: Double? = nil,
        minElevation: Double? = nil,
        maxElevation: Double? = nil,
        averageSpeed: Double? = nil,
        maxSpeed: Double? = nil,
        averageHeartRate: Int? = nil,
        maxHeartRate: Int? = nil,
        averageCadence: Int? = nil,
        averagePower: Int? = nil,
        maxPower: Int? = nil,
        minTemperature: Double? = nil,
        maxTemperature: Double? = nil,
        totalCalories: Int? = nil,
        pointCount: Int = 0
    ) {
        self.source = source
        self.totalDistance = totalDistance
        self.elapsedDuration = elapsedDuration
        self.movingDuration = movingDuration
        self.elevationGain = elevationGain
        self.elevationLoss = elevationLoss
        self.minElevation = minElevation
        self.maxElevation = maxElevation
        self.averageSpeed = averageSpeed
        self.maxSpeed = maxSpeed
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.averageCadence = averageCadence
        self.averagePower = averagePower
        self.maxPower = maxPower
        self.minTemperature = minTemperature
        self.maxTemperature = maxTemperature
        self.totalCalories = totalCalories
        self.pointCount = pointCount
    }
}

public struct TrackBounds: Sendable, Equatable {
    public var minLatitude: Double
    public var maxLatitude: Double
    public var minLongitude: Double
    public var maxLongitude: Double

    public init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
    }

    public var center: TrackCoordinate {
        TrackCoordinate(
            latitude: (minLatitude + maxLatitude) / 2.0,
            longitude: (minLongitude + maxLongitude) / 2.0
        )
    }

    public func coordinateRegion(paddingFactor: Double = 1.25) -> MKCoordinateRegion {
        let latSpan = max((maxLatitude - minLatitude) * paddingFactor, 0.005)
        let lonSpan = max((maxLongitude - minLongitude) * paddingFactor, 0.005)
        return MKCoordinateRegion(
            center: center.clCoordinate,
            span: MKCoordinateSpan(
                latitudeDelta: min(latSpan, 175.0),
                longitudeDelta: min(lonSpan, 355.0)
            )
        )
    }
}

// MARK: - Telemetry Chart Types

public enum TelemetryMetric: String, CaseIterable, Identifiable, Sendable {
    case elevation
    case speed
    case heartRate
    case cadence
    case power
    case temperature

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .elevation: return "Elevation"
        case .speed: return "Speed"
        case .heartRate: return "Heart Rate"
        case .cadence: return "Cadence"
        case .power: return "Power"
        case .temperature: return "Temperature"
        }
    }

    public var systemImage: String {
        switch self {
        case .elevation: return "mountain.2.fill"
        case .speed: return "speedometer"
        case .heartRate: return "heart.fill"
        case .cadence: return "figure.run"
        case .power: return "bolt.fill"
        case .temperature: return "thermometer.medium"
        }
    }

    public func unitLabel(units: UnitPreference) -> String {
        switch self {
        case .elevation: return TrackFormatter.elevationUnitLabel(units: units)
        case .speed: return TrackFormatter.speedUnitLabel(units: units)
        case .heartRate: return "bpm"
        case .cadence: return "rpm"
        case .power: return "W"
        case .temperature: return TrackFormatter.temperatureUnitLabel(units: units)
        }
    }

    public func rawValue(from point: TrackPoint) -> Double? {
        switch self {
        case .elevation: return point.elevation
        case .speed: return point.speed
        case .heartRate: return point.heartRate.map(Double.init)
        case .cadence: return point.cadence.map(Double.init)
        case .power: return point.power.map(Double.init)
        case .temperature: return point.temperature
        }
    }

    public func displayValue(from raw: Double, units: UnitPreference) -> Double {
        switch self {
        case .elevation: return TrackFormatter.elevationAxisValue(raw, units: units)
        case .speed: return TrackFormatter.speedAxisValue(raw, units: units)
        case .heartRate, .cadence, .power: return raw
        case .temperature: return TrackFormatter.temperatureAxisValue(raw, units: units)
        }
    }

    public func rawValue(fromDisplayValue displayValue: Double, units: UnitPreference) -> Double {
        switch self {
        case .elevation:
            return units.usesMetric() ? displayValue : (displayValue / 3.28084)
        case .speed:
            let si = units.usesMetric() ? (displayValue / 3.6) : (displayValue / 2.23693629)
            return max(0.0, si)
        case .heartRate, .cadence, .power:
            return max(0.0, displayValue.rounded())
        case .temperature:
            return units.usesMetric() ? displayValue : ((displayValue - 32.0) * 5.0 / 9.0)
        }
    }

    public func formattedValue(_ raw: Double, units: UnitPreference) -> String {
        switch self {
        case .elevation: return TrackFormatter.elevation(raw, units: units)
        case .speed: return TrackFormatter.speed(raw, units: units)
        case .heartRate: return "\(Int(raw.rounded())) bpm"
        case .cadence: return "\(Int(raw.rounded())) rpm"
        case .power: return "\(Int(raw.rounded())) W"
        case .temperature: return TrackFormatter.temperature(raw, units: units)
        }
    }

    /// Returns the metric shifted by `step` (e.g., `+1` for next, `-1` for previous) within `available`,
    /// wrapping around both ends. Returns `nil` when `available` is empty.
    public static func cycled(
        from current: TelemetryMetric,
        in available: [TelemetryMetric],
        by step: Int
    ) -> TelemetryMetric? {
        guard !available.isEmpty else { return nil }
        let currentIndex = available.firstIndex(of: current) ?? 0
        let count = available.count
        let nextIndex = ((currentIndex + step) % count + count) % count
        return available[nextIndex]
    }
}

public enum TelemetryXAxis: String, CaseIterable, Identifiable, Sendable {
    case distance
    case time

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .distance: return "Distance"
        case .time: return "Time"
        }
    }
}

public struct TelemetrySample: Identifiable, Sendable, Equatable {
    public let id: Int
    public let xValue: Double          // meters (for .distance) or elapsed seconds (for .time)
    public let rawValue: Double        // canonical SI value
    public let coordinate: TrackCoordinate?
    public let timestamp: Date?
    public let distanceMeters: Double
    public let elapsedSeconds: Double

    public init(
        id: Int,
        xValue: Double,
        rawValue: Double,
        coordinate: TrackCoordinate?,
        timestamp: Date?,
        distanceMeters: Double,
        elapsedSeconds: Double
    ) {
        self.id = id
        self.xValue = xValue
        self.rawValue = rawValue
        self.coordinate = coordinate
        self.timestamp = timestamp
        self.distanceMeters = distanceMeters
        self.elapsedSeconds = elapsedSeconds
    }
}

// MARK: - Analytics Engine

public enum TrackAnalytics {
    /// Earth radius in meters (WGS84 mean radius).
    private static let earthRadiusMeters = 6_371_008.8

    /// Great-circle Haversine distance in meters between two WGS84 coordinates.
    public static func haversineDistance(from a: TrackCoordinate, to b: TrackCoordinate) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0

        let sinHalfLat = sin(dLat / 2.0)
        let sinHalfLon = sin(dLon / 2.0)
        let h = sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon
        let c = 2.0 * atan2(sqrt(h), sqrt(max(0.0, 1.0 - h)))
        return earthRadiusMeters * c
    }

    /// Populates cumulative `distance` and derived `speed` on points where missing.
    public static func populateDerivedMetrics(tracks: inout [Track], routes: inout [Route]) {
        for tIdx in tracks.indices {
            var runningDistance = 0.0
            var previousCoord: TrackCoordinate?
            var previousTime: Date?

            for sIdx in tracks[tIdx].segments.indices {
                previousCoord = nil
                previousTime = nil
                for pIdx in tracks[tIdx].segments[sIdx].points.indices {
                    var pt = tracks[tIdx].segments[sIdx].points[pIdx]
                    var stepDist = 0.0
                    if let prev = previousCoord, let curr = pt.coordinate {
                        stepDist = haversineDistance(from: prev, to: curr)
                    }

                    if let existingDist = pt.distance {
                        runningDistance = max(runningDistance, existingDist)
                    } else {
                        runningDistance += stepDist
                        pt.distance = runningDistance
                    }

                    if pt.speed == nil, let prevT = previousTime, let currT = pt.timestamp {
                        let dt = currT.timeIntervalSince(prevT)
                        if dt > 0.25 && dt < 300.0 && stepDist >= 0 {
                            let derived = stepDist / dt
                            if derived.isFinite && derived < 120.0 {
                                pt.speed = derived
                            }
                        }
                    }

                    if pt.coordinate != nil { previousCoord = pt.coordinate }
                    if pt.timestamp != nil { previousTime = pt.timestamp }
                    tracks[tIdx].segments[sIdx].points[pIdx] = pt
                }
            }
        }

        for rIdx in routes.indices {
            var runningDistance = 0.0
            var previousCoord: TrackCoordinate?
            for pIdx in routes[rIdx].points.indices {
                var pt = routes[rIdx].points[pIdx]
                if let prev = previousCoord, let curr = pt.coordinate {
                    runningDistance += haversineDistance(from: prev, to: curr)
                }
                if pt.distance == nil {
                    pt.distance = runningDistance
                }
                if pt.coordinate != nil { previousCoord = pt.coordinate }
                routes[rIdx].points[pIdx] = pt
            }
        }
    }

    /// Computes bounding box across coordinates.
    public static func bounds(for coordinates: [TrackCoordinate]) -> TrackBounds? {
        guard let first = coordinates.first else { return nil }
        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude

        for c in coordinates {
            if c.latitude < minLat { minLat = c.latitude }
            if c.latitude > maxLat { maxLat = c.latitude }
            if c.longitude < minLon { minLon = c.longitude }
            if c.longitude > maxLon { maxLon = c.longitude }
        }
        return TrackBounds(minLatitude: minLat, maxLatitude: maxLat, minLongitude: minLon, maxLongitude: maxLon)
    }

    /// Computes bounding box for a document (optionally filtered to visible track/route IDs).
    public static func bounds(
        for document: TrackDocumentModel,
        visibleTrackIDs: Set<UUID>? = nil,
        visibleRouteIDs: Set<UUID>? = nil,
        includeWaypoints: Bool = true
    ) -> TrackBounds? {
        var coords: [TrackCoordinate] = []
        for track in document.tracks {
            if let visibleTrackIDs, !visibleTrackIDs.contains(track.id) { continue }
            coords.append(contentsOf: track.allCoordinates)
        }
        for route in document.routes {
            if let visibleRouteIDs, !visibleRouteIDs.contains(route.id) { continue }
            coords.append(contentsOf: route.coordinates)
        }
        if includeWaypoints {
            coords.append(contentsOf: document.waypoints.map(\.coordinate))
        }
        return bounds(for: coords)
    }

    /// Computes summary statistics for a document.
    /// Prefers device-reported FIT session summaries when `preferDeviceSummary` is true (unfiltered view),
    /// filling any missing values from points; otherwise computes directly from visible tracks/routes.
    public static func statistics(
        for document: TrackDocumentModel,
        visibleTrackIDs: Set<UUID>? = nil,
        visibleRouteIDs: Set<UUID>? = nil,
        selectedLap: LapSummary? = nil
    ) -> TrackStatistics {
        // If a specific FIT lap is focused, show that lap's summary
        if let lap = selectedLap {
            return TrackStatistics(
                source: .deviceSession,
                totalDistance: lap.totalDistance,
                elapsedDuration: lap.totalElapsedTime,
                movingDuration: lap.totalTimerTime,
                elevationGain: lap.totalAscent,
                elevationLoss: lap.totalDescent,
                averageSpeed: lap.averageSpeed,
                maxSpeed: lap.maxSpeed,
                averageHeartRate: lap.averageHeartRate,
                maxHeartRate: lap.maxHeartRate,
                averageCadence: lap.averageCadence,
                averagePower: lap.averagePower,
                maxPower: lap.maxPower,
                totalCalories: lap.totalCalories,
                pointCount: 0
            )
        }

        let isFiltered: Bool = {
            if let visibleTrackIDs, visibleTrackIDs.count != document.tracks.count { return true }
            if let visibleRouteIDs, visibleRouteIDs.count != document.routes.count { return true }
            return false
        }()

        // Collect active segments for point-based computation
        var segments: [[TrackPoint]] = []
        for track in document.tracks {
            if let visibleTrackIDs, !visibleTrackIDs.contains(track.id) { continue }
            for seg in track.segments where !seg.points.isEmpty {
                segments.append(seg.points)
            }
        }
        if segments.isEmpty {
            for route in document.routes {
                if let visibleRouteIDs, !visibleRouteIDs.contains(route.id) { continue }
                if !route.points.isEmpty {
                    segments.append(route.points)
                }
            }
        }

        var computed = computeStatistics(from: segments)

        // When unfiltered and FIT session summaries are present, prefer device-reported totals
        if !isFiltered && !document.sessions.isEmpty {
            let sessions = document.sessions
            let sumDistance = sessions.compactMap(\.totalDistance).reduce(0, +)
            let sumElapsed = sessions.compactMap(\.totalElapsedTime).reduce(0, +)
            let sumTimer = sessions.compactMap(\.totalTimerTime).reduce(0, +)
            let sumAscent = sessions.compactMap(\.totalAscent).reduce(0, +)
            let sumDescent = sessions.compactMap(\.totalDescent).reduce(0, +)
            let sumCalories = sessions.compactMap(\.totalCalories).reduce(0, +)

            let hasDist = sessions.contains { $0.totalDistance != nil }
            let hasElapsed = sessions.contains { $0.totalElapsedTime != nil }
            let hasTimer = sessions.contains { $0.totalTimerTime != nil }
            let hasAscent = sessions.contains { $0.totalAscent != nil }
            let hasDescent = sessions.contains { $0.totalDescent != nil }
            let hasCalories = sessions.contains { $0.totalCalories != nil }

            computed.source = .deviceSession
            if hasDist { computed.totalDistance = sumDistance }
            if hasElapsed { computed.elapsedDuration = sumElapsed }
            if hasTimer { computed.movingDuration = sumTimer }
            if hasAscent { computed.elevationGain = sumAscent }
            if hasDescent { computed.elevationLoss = sumDescent }
            if hasCalories { computed.totalCalories = sumCalories }

            if let minAlt = sessions.compactMap(\.minAltitude).min() {
                computed.minElevation = minAlt
            }
            if let maxAlt = sessions.compactMap(\.maxAltitude).max() {
                computed.maxElevation = maxAlt
            }
            if let maxSpd = sessions.compactMap(\.maxSpeed).max() {
                computed.maxSpeed = maxSpd
            }
            if let avgSpd = sessions.compactMap(\.averageSpeed).first {
                computed.averageSpeed = avgSpd
            } else if let dist = computed.totalDistance, let dur = computed.movingDuration ?? computed.elapsedDuration, dur > 0 {
                computed.averageSpeed = dist / dur
            }
            if let avgHR = sessions.compactMap(\.averageHeartRate).first {
                computed.averageHeartRate = avgHR
            }
            if let maxHR = sessions.compactMap(\.maxHeartRate).max() {
                computed.maxHeartRate = maxHR
            }
            if let avgCad = sessions.compactMap(\.averageCadence).first {
                computed.averageCadence = avgCad
            }
            if let avgPwr = sessions.compactMap(\.averagePower).first {
                computed.averagePower = avgPwr
            }
            if let maxPwr = sessions.compactMap(\.maxPower).max() {
                computed.maxPower = maxPwr
            }
        }

        return computed
    }

    public static func computeStatistics(from segments: [[TrackPoint]]) -> TrackStatistics {
        let allPoints = segments.flatMap { $0 }
        guard !allPoints.isEmpty else {
            return TrackStatistics(source: .computedFromPoints, pointCount: 0)
        }

        var totalDistance = 0.0
        var hasDistance = false
        var movingSeconds = 0.0
        var hasMoving = false

        var elevationGain = 0.0
        var elevationLoss = 0.0
        var minEle: Double?
        var maxEle: Double?

        var maxSpeed: Double?
        var hrSum = 0
        var hrCount = 0
        var maxHR: Int?
        var cadSum = 0
        var cadCount = 0
        var powerSum = 0
        var powerCount = 0
        var maxPower: Int?
        var minTemp: Double?
        var maxTemp: Double?

        let elevationDeadband = 2.0 // meters hysteresis to avoid GPS altitude noise

        for segment in segments {
            var prevCoord: TrackCoordinate?
            var prevTime: Date?
            var refElevation: Double?

            // If segment has explicit monotonic FIT distances, prefer their delta
            let firstDist = segment.first?.distance
            let lastDist = segment.last?.distance
            var segmentGPSDist = 0.0

            for pt in segment {
                if let prev = prevCoord, let curr = pt.coordinate {
                    let step = haversineDistance(from: prev, to: curr)
                    segmentGPSDist += step
                    hasDistance = true

                    if let prevT = prevTime, let currT = pt.timestamp {
                        let dt = currT.timeIntervalSince(prevT)
                        if dt > 0 && dt < 300 {
                            let stepSpeed = pt.speed ?? (step / dt)
                            if stepSpeed > 0.3 {
                                movingSeconds += dt
                                hasMoving = true
                            }
                        }
                    }
                } else if let prevT = prevTime, let currT = pt.timestamp {
                    // Indoor / GPS-less activity moving time via speed or power/cadence
                    let dt = currT.timeIntervalSince(prevT)
                    if dt > 0 && dt < 300 {
                        if (pt.speed ?? 0) > 0.2 || (pt.power ?? 0) > 0 || (pt.cadence ?? 0) > 0 {
                            movingSeconds += dt
                            hasMoving = true
                        }
                    }
                }

                if let ele = pt.elevation {
                    minEle = minEle.map { min($0, ele) } ?? ele
                    maxEle = maxEle.map { max($0, ele) } ?? ele

                    if let ref = refElevation {
                        let delta = ele - ref
                        if delta >= elevationDeadband {
                            elevationGain += delta
                            refElevation = ele
                        } else if delta <= -elevationDeadband {
                            elevationLoss += -delta
                            refElevation = ele
                        }
                    } else {
                        refElevation = ele
                    }
                }

                if let spd = pt.speed, spd.isFinite && spd >= 0 {
                    maxSpeed = maxSpeed.map { max($0, spd) } ?? spd
                }
                if let hr = pt.heartRate, hr > 0 {
                    hrSum += hr
                    hrCount += 1
                    maxHR = maxHR.map { max($0, hr) } ?? hr
                }
                if let cad = pt.cadence, cad > 0 {
                    cadSum += cad
                    cadCount += 1
                }
                if let pwr = pt.power, pwr >= 0 {
                    powerSum += pwr
                    powerCount += 1
                    maxPower = maxPower.map { max($0, pwr) } ?? pwr
                }
                if let temp = pt.temperature {
                    minTemp = minTemp.map { min($0, temp) } ?? temp
                    maxTemp = maxTemp.map { max($0, temp) } ?? temp
                }

                if pt.coordinate != nil { prevCoord = pt.coordinate }
                if pt.timestamp != nil { prevTime = pt.timestamp }
            }

            if segmentGPSDist > 0 {
                totalDistance += segmentGPSDist
            } else if let firstDist, let lastDist, lastDist >= firstDist, lastDist > 0 {
                totalDistance += (lastDist - firstDist)
                hasDistance = true
            }
        }

        let timestamps = allPoints.compactMap(\.timestamp)
        let elapsedDuration: TimeInterval? = {
            guard let first = timestamps.first, let last = timestamps.last, last >= first else { return nil }
            return last.timeIntervalSince(first)
        }()

        let durationForAvg = (hasMoving && movingSeconds > 0) ? movingSeconds : elapsedDuration
        let avgSpeed: Double? = {
            if hasDistance, let dur = durationForAvg, dur > 0 {
                return totalDistance / dur
            }
            let speeds = allPoints.compactMap(\.speed).filter { $0.isFinite && $0 >= 0 }
            guard !speeds.isEmpty else { return nil }
            return speeds.reduce(0, +) / Double(speeds.count)
        }()

        return TrackStatistics(
            source: .computedFromPoints,
            totalDistance: hasDistance ? totalDistance : nil,
            elapsedDuration: elapsedDuration,
            movingDuration: hasMoving ? movingSeconds : nil,
            elevationGain: minEle != nil ? elevationGain : nil,
            elevationLoss: minEle != nil ? elevationLoss : nil,
            minElevation: minEle,
            maxElevation: maxEle,
            averageSpeed: avgSpeed,
            maxSpeed: maxSpeed,
            averageHeartRate: hrCount > 0 ? Int((Double(hrSum) / Double(hrCount)).rounded()) : nil,
            maxHeartRate: maxHR,
            averageCadence: cadCount > 0 ? Int((Double(cadSum) / Double(cadCount)).rounded()) : nil,
            averagePower: powerCount > 0 ? Int((Double(powerSum) / Double(powerCount)).rounded()) : nil,
            maxPower: maxPower,
            minTemperature: minTemp,
            maxTemperature: maxTemp,
            totalCalories: nil,
            pointCount: allPoints.count
        )
    }

    // MARK: - Telemetry Series Extraction & LTTB Decimation

    /// Returns which telemetry metrics have at least 2 valid values in the given points.
    public static func availableMetrics(in points: [TrackPoint]) -> [TelemetryMetric] {
        TelemetryMetric.allCases.filter { metric in
            var count = 0
            for pt in points {
                if metric.rawValue(from: pt) != nil {
                    count += 1
                    if count >= 2 { return true }
                }
            }
            return false
        }
    }

    /// Builds a downsampled telemetry series suitable for smooth interactive Swift Charts scrubbing.
    public static func telemetrySeries(
        from points: [TrackPoint],
        metric: TelemetryMetric,
        xAxis: TelemetryXAxis,
        maxSamples: Int = 450
    ) -> [TelemetrySample] {
        guard !points.isEmpty else { return [] }
        let startTimestamp = points.compactMap(\.timestamp).first
        var runningDistance = 0.0
        var prevCoord: TrackCoordinate?

        var rawSamples: [TelemetrySample] = []
        rawSamples.reserveCapacity(points.count)

        for (index, pt) in points.enumerated() {
            if let prev = prevCoord, let curr = pt.coordinate {
                runningDistance += haversineDistance(from: prev, to: curr)
            }
            if pt.coordinate != nil { prevCoord = pt.coordinate }

            let dist = pt.distance ?? runningDistance
            let elapsed: Double
            if let start = startTimestamp, let ts = pt.timestamp {
                elapsed = max(0, ts.timeIntervalSince(start))
            } else {
                elapsed = Double(index)
            }

            guard let value = metric.rawValue(from: pt), value.isFinite else { continue }
            let xVal = (xAxis == .distance) ? dist : elapsed
            rawSamples.append(
                TelemetrySample(
                    id: rawSamples.count,
                    xValue: xVal,
                    rawValue: value,
                    coordinate: pt.coordinate,
                    timestamp: pt.timestamp,
                    distanceMeters: dist,
                    elapsedSeconds: elapsed
                )
            )
        }

        if rawSamples.count <= maxSamples || maxSamples < 3 {
            return rawSamples
        }
        return downsampleLTTB(rawSamples, targetCount: maxSamples)
    }

    /// Largest-Triangle-Three-Buckets downsampling preserves visual peaks and valleys while capping point count.
    public static func downsampleLTTB(_ samples: [TelemetrySample], targetCount: Int) -> [TelemetrySample] {
        guard samples.count > targetCount, targetCount >= 3 else { return samples }

        var result: [TelemetrySample] = []
        result.reserveCapacity(targetCount)
        result.append(samples[0])

        let bucketSize = Double(samples.count - 2) / Double(targetCount - 2)
        var aIndex = 0

        for i in 0..<(targetCount - 2) {
            let nextRangeStart = Int(floor(Double(i + 1) * bucketSize)) + 1
            let nextRangeEnd = min(Int(floor(Double(i + 2) * bucketSize)) + 1, samples.count)
            let nextCount = max(1, nextRangeEnd - nextRangeStart)

            var avgX = 0.0
            var avgY = 0.0
            for j in nextRangeStart..<nextRangeEnd {
                avgX += samples[j].xValue
                avgY += samples[j].rawValue
            }
            avgX /= Double(nextCount)
            avgY /= Double(nextCount)

            let rangeStart = Int(floor(Double(i) * bucketSize)) + 1
            let rangeEnd = min(Int(floor(Double(i + 1) * bucketSize)) + 1, samples.count - 1)

            let pointA = samples[aIndex]
            var maxArea = -1.0
            var bestIndex = rangeStart

            for j in rangeStart..<rangeEnd {
                let area = abs(
                    (pointA.xValue - avgX) * (samples[j].rawValue - pointA.rawValue) -
                    (pointA.xValue - samples[j].xValue) * (avgY - pointA.rawValue)
                ) * 0.5
                if area > maxArea {
                    maxArea = area
                    bestIndex = j
                }
            }

            result.append(samples[bestIndex])
            aIndex = bestIndex
        }

        result.append(samples[samples.count - 1])
        return result
    }

    // MARK: - Douglas-Peucker Polyline Simplification

    /// Simplifies a coordinate polyline for responsive map rendering without mutating source track points.
    /// Uses iterative Douglas-Peucker in degrees (tolerance automatically scales if needed to stay under `maxPoints`).
    public static func simplifyPolyline(
        _ coordinates: [TrackCoordinate],
        maxPoints: Int = 2500
    ) -> [TrackCoordinate] {
        guard coordinates.count > maxPoints, maxPoints >= 4 else { return coordinates }

        // Estimate bounding diagonal to choose an appropriate initial epsilon
        guard let b = bounds(for: coordinates) else { return coordinates }
        let diagonal = hypot(b.maxLatitude - b.minLatitude, b.maxLongitude - b.minLongitude)
        if diagonal <= 0 { return [coordinates[0], coordinates[coordinates.count - 1]] }

        var epsilon = diagonal / Double(maxPoints) * 0.5
        var simplified = douglasPeucker(coordinates, epsilon: epsilon)

        var iterations = 0
        while simplified.count > maxPoints && iterations < 8 {
            epsilon *= 1.8
            simplified = douglasPeucker(coordinates, epsilon: epsilon)
            iterations += 1
        }
        return simplified
    }

    public static func douglasPeucker(_ points: [TrackCoordinate], epsilon: Double) -> [TrackCoordinate] {
        guard points.count > 2, epsilon > 0 else { return points }

        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        var stack: [(Int, Int)] = [(0, points.count - 1)]
        let epsSquared = epsilon * epsilon

        while let (start, end) = stack.popLast() {
            guard end - start > 1 else { continue }
            var maxDistSq = -1.0
            var splitIndex = start

            let a = points[start]
            let b = points[end]
            for i in (start + 1)..<end {
                let dSq = perpendicularDistanceSquared(points[i], lineStart: a, lineEnd: b)
                if dSq > maxDistSq {
                    maxDistSq = dSq
                    splitIndex = i
                }
            }

            if maxDistSq > epsSquared {
                keep[splitIndex] = true
                stack.append((start, splitIndex))
                stack.append((splitIndex, end))
            }
        }

        var result: [TrackCoordinate] = []
        result.reserveCapacity(points.count / 4)
        for i in 0..<points.count where keep[i] {
            result.append(points[i])
        }
        return result
    }

    private static func perpendicularDistanceSquared(
        _ p: TrackCoordinate,
        lineStart a: TrackCoordinate,
        lineEnd b: TrackCoordinate
    ) -> Double {
        let dx = b.longitude - a.longitude
        let dy = b.latitude - a.latitude
        let lenSq = dx * dx + dy * dy
        if lenSq == 0 {
            let px = p.longitude - a.longitude
            let py = p.latitude - a.latitude
            return px * px + py * py
        }
        let t = max(0.0, min(1.0, ((p.longitude - a.longitude) * dx + (p.latitude - a.latitude) * dy) / lenSq))
        let projX = a.longitude + t * dx
        let projY = a.latitude + t * dy
        let ex = p.longitude - projX
        let ey = p.latitude - projY
        return ex * ex + ey * ey
    }
}
