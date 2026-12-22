//
//  TrackEditorEngine.swift
//  TrackCore
//

import Foundation

/// Identifies all tracks, a single track, or a single route within a `TrackDocumentModel` being edited.
public enum EditableSeriesTarget: Hashable, Identifiable, Sendable {
    case allTracks
    case track(UUID)
    case route(UUID)

    public var id: String {
        switch self {
        case .allTracks: return "all-tracks"
        case .track(let uuid): return "track-\(uuid.uuidString)"
        case .route(let uuid): return "route-\(uuid.uuidString)"
        }
    }

    public var isTrack: Bool {
        switch self {
        case .allTracks, .track: return true
        case .route: return false
        }
    }

    public func displayName(in document: TrackDocumentModel) -> String {
        switch self {
        case .allTracks:
            let nonEmptyTracks = document.tracks.filter { !$0.allPoints.isEmpty }
            if nonEmptyTracks.count == 1, let only = nonEmptyTracks.first {
                return only.displayName
            }
            return "All Tracks (\(nonEmptyTracks.count))"
        case .track(let id):
            return document.tracks.first(where: { $0.id == id })?.displayName ?? "Track"
        case .route(let id):
            return document.routes.first(where: { $0.id == id })?.displayName ?? "Route"
        }
    }
}

/// Flattened 1:1 point entry for scrubbing and surgical point editing.
public struct EditablePointEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let flatIndex: Int
    public let trackIndex: Int
    public let segmentIndex: Int
    public let localSegmentIndex: Int
    public let pointIndexInSegment: Int
    public let point: TrackPoint
    public let cumulativeDistanceMeters: Double
    public let elapsedSeconds: TimeInterval?
    public let stepDistanceFromPrevious: Double?
    public let impliedSpeedFromPrevious: Double?

    public init(
        id: UUID,
        flatIndex: Int,
        trackIndex: Int = 0,
        segmentIndex: Int,
        localSegmentIndex: Int? = nil,
        pointIndexInSegment: Int,
        point: TrackPoint,
        cumulativeDistanceMeters: Double,
        elapsedSeconds: TimeInterval?,
        stepDistanceFromPrevious: Double?,
        impliedSpeedFromPrevious: Double?
    ) {
        self.id = id
        self.flatIndex = flatIndex
        self.trackIndex = trackIndex
        self.segmentIndex = segmentIndex
        self.localSegmentIndex = localSegmentIndex ?? segmentIndex
        self.pointIndexInSegment = pointIndexInSegment
        self.point = point
        self.cumulativeDistanceMeters = cumulativeDistanceMeters
        self.elapsedSeconds = elapsedSeconds
        self.stepDistanceFromPrevious = stepDistanceFromPrevious
        self.impliedSpeedFromPrevious = impliedSpeedFromPrevious
    }
}

/// A point automatically flagged as a likely GPS spike / outlier.
public struct DetectedSpike: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let flatIndex: Int
    public let jumpMeters: Double
    public let reason: String

    public init(id: UUID, flatIndex: Int, jumpMeters: Double, reason: String) {
        self.id = id
        self.flatIndex = flatIndex
        self.jumpMeters = jumpMeters
        self.reason = reason
    }
}

/// Controls what happens to a track segment when cutting out a middle range of points.
public enum CutRangeMode: String, CaseIterable, Sendable {
    /// Removes the selected points and connects the points before and after in one continuous segment.
    case bridgeGap
    /// Removes the selected points and creates a `<trkseg>` break so no straight line bridges the gap.
    case splitSegment
}

/// Live summary of a selected point index range.
public struct RangeDeltaSummary: Sendable, Equatable {
    public let pointCount: Int
    public let distanceMeters: Double
    public let durationSeconds: TimeInterval?

    public init(pointCount: Int, distanceMeters: Double, durationSeconds: TimeInterval?) {
        self.pointCount = pointCount
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
    }
}

/// Result of splitting a track document inclusively at a point:
/// `first` ends with the split point and `second` starts with a copy of the same point.
public struct TrackSplitResult: Sendable, Equatable {
    public var first: TrackDocumentModel
    public var second: TrackDocumentModel

    public init(first: TrackDocumentModel, second: TrackDocumentModel) {
        self.first = first
        self.second = second
    }
}

/// Controls how tracks and segments from multiple files are arranged when combined.
public enum CombineTrackMode: String, CaseIterable, Identifiable, Sendable {
    /// Preserves each input track as its own `<trk>` element.
    case separateTracks
    /// Combines all input tracks into one `<trk>` while preserving `<trkseg>` breaks between files.
    case singleTrackSeparateSegments
    /// Joins all track points end-to-end into a single continuous `<trkseg>`.
    case singleContinuousSegment

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .separateTracks:
            return "Separate Tracks"
        case .singleTrackSeparateSegments:
            return "One Track (Keep Gaps)"
        case .singleContinuousSegment:
            return "One Continuous Segment"
        }
    }

    public var detailDescription: String {
        switch self {
        case .separateTracks:
            return "Keeps each file's tracks separate with their own names and colors."
        case .singleTrackSeparateSegments:
            return "Merges into one track with segment breaks between files (no connecting lines across gaps)."
        case .singleContinuousSegment:
            return "Joins all points end-to-end into a single continuous track segment."
        }
    }
}

/// Position where dropped or appended track files are inserted relative to the current document.
public enum TrackInsertPosition: String, CaseIterable, Sendable {
    case start
    case end
}

/// Deterministic, value-type GPX editing engine supporting single-point deletion,
/// start/end trimming, middle-section cutting/splitting, and GPS spike detection.
public enum TrackEditorEngine {
    /// Lists all editable track and route series in a document.
    /// When 2 or more non-empty tracks exist, `.allTracks` is listed first so the scrubber
    /// represents every track and segment sequentially by default.
    public static func editableTargets(in document: TrackDocumentModel) -> [EditableSeriesTarget] {
        var targets: [EditableSeriesTarget] = []
        let nonEmptyTracks = document.tracks.filter { !$0.allPoints.isEmpty }
        if nonEmptyTracks.count > 1 {
            targets.append(.allTracks)
        }
        for track in nonEmptyTracks {
            targets.append(.track(track.id))
        }
        for route in document.routes where !route.points.isEmpty {
            targets.append(.route(route.id))
        }
        return targets
    }

    /// Returns a 1:1 flattened array of all points in the chosen target (all tracks, a single track,
    /// or a route) with per-segment step analytics and sequential track/segment indices.
    public static func points(
        in document: TrackDocumentModel,
        target: EditableSeriesTarget
    ) -> [EditablePointEntry] {
        struct SegmentSource {
            let trackIndex: Int
            let localSegmentIndex: Int
            let points: [TrackPoint]
        }

        let sources: [SegmentSource]
        switch target {
        case .allTracks:
            var collected: [SegmentSource] = []
            for (tIdx, track) in document.tracks.enumerated() {
                for (sIdx, seg) in track.segments.enumerated() where !seg.points.isEmpty {
                    collected.append(SegmentSource(trackIndex: tIdx, localSegmentIndex: sIdx, points: seg.points))
                }
            }
            sources = collected

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }) else { return [] }
            sources = document.tracks[tIdx].segments.enumerated().compactMap { sIdx, seg in
                seg.points.isEmpty ? nil : SegmentSource(trackIndex: tIdx, localSegmentIndex: sIdx, points: seg.points)
            }

        case .route(let id):
            guard let route = document.routes.first(where: { $0.id == id }) else { return [] }
            sources = route.points.isEmpty ? [] : [SegmentSource(trackIndex: 0, localSegmentIndex: 0, points: route.points)]
        }

        let startTimestamp = sources.lazy.flatMap(\.points).compactMap(\.timestamp).first
        var entries: [EditablePointEntry] = []
        let totalCount = sources.reduce(0) { $0 + $1.points.count }
        entries.reserveCapacity(totalCount)

        var flatIndex = 0
        var cumulativeDistance = 0.0

        for (globalSegIdx, source) in sources.enumerated() {
            var prevCoord: TrackCoordinate?
            var prevTime: Date?

            for (ptIdx, pt) in source.points.enumerated() {
                var stepDist: Double?
                var impliedSpeed: Double?

                if let prev = prevCoord, let curr = pt.coordinate {
                    let dist = TrackAnalytics.haversineDistance(from: prev, to: curr)
                    stepDist = dist
                    cumulativeDistance += dist

                    if let prevT = prevTime, let currT = pt.timestamp {
                        let dt = currT.timeIntervalSince(prevT)
                        if dt > 0.05 {
                            impliedSpeed = dist / dt
                        }
                    }
                }

                let elapsed: TimeInterval?
                if let start = startTimestamp, let ts = pt.timestamp {
                    elapsed = max(0, ts.timeIntervalSince(start))
                } else {
                    elapsed = nil
                }

                entries.append(
                    EditablePointEntry(
                        id: pt.id,
                        flatIndex: flatIndex,
                        trackIndex: source.trackIndex,
                        segmentIndex: globalSegIdx,
                        localSegmentIndex: source.localSegmentIndex,
                        pointIndexInSegment: ptIdx,
                        point: pt,
                        cumulativeDistanceMeters: cumulativeDistance,
                        elapsedSeconds: elapsed,
                        stepDistanceFromPrevious: stepDist,
                        impliedSpeedFromPrevious: impliedSpeed
                    )
                )

                if pt.coordinate != nil { prevCoord = pt.coordinate }
                if pt.timestamp != nil { prevTime = pt.timestamp }
                flatIndex += 1
            }
        }

        return entries
    }

    /// Flat indices where a new `<trkseg>` or `<trk>` begins (excluding index 0).
    public static func segmentBreakIndices(in entries: [EditablePointEntry]) -> [Int] {
        guard entries.count > 1 else { return [] }
        var breaks: [Int] = []
        for idx in 1..<entries.count {
            if entries[idx].segmentIndex != entries[idx - 1].segmentIndex {
                breaks.append(idx)
            }
        }
        return breaks
    }

    /// Flat indices where a new `<trk>` begins (excluding index 0).
    public static func trackBreakIndices(in entries: [EditablePointEntry]) -> [Int] {
        guard entries.count > 1 else { return [] }
        var breaks: [Int] = []
        for idx in 1..<entries.count {
            if entries[idx].trackIndex != entries[idx - 1].trackIndex {
                breaks.append(idx)
            }
        }
        return breaks
    }

    /// Summarizes the point count, covered distance, and elapsed duration within `range`.
    public static func rangeSummary(
        entries: [EditablePointEntry],
        range: ClosedRange<Int>
    ) -> RangeDeltaSummary {
        guard !entries.isEmpty else {
            return RangeDeltaSummary(pointCount: 0, distanceMeters: 0, durationSeconds: nil)
        }
        let lower = max(0, min(range.lowerBound, entries.count - 1))
        let upper = max(lower, min(range.upperBound, entries.count - 1))

        var distance = 0.0
        if lower < upper {
            for idx in (lower + 1)...upper {
                if entries[idx].segmentIndex == entries[idx - 1].segmentIndex,
                   let step = entries[idx].stepDistanceFromPrevious {
                    distance += step
                }
            }
        }

        let timestamps = entries[lower...upper].compactMap { $0.point.timestamp }
        let duration: TimeInterval?
        if let first = timestamps.first, let last = timestamps.last, last >= first {
            duration = last.timeIntervalSince(first)
        } else {
            duration = nil
        }

        return RangeDeltaSummary(
            pointCount: upper - lower + 1,
            distanceMeters: distance,
            durationSeconds: duration
        )
    }

    // MARK: - Wayward Point / GPS Spike Detection

    /// Detects likely GPS spikes (sharp out-and-back jumps, endpoint glitches, or impossible speeds)
    /// without falsely flagging intentional `<trkseg>` breaks or normal curved trails.
    public static func detectSpikes(in entries: [EditablePointEntry]) -> [DetectedSpike] {
        guard entries.count >= 3 else { return [] }

        // Group entries by segmentIndex so segment breaks are never flagged as spikes
        var segments: [[EditablePointEntry]] = []
        for entry in entries {
            if segments.last?.first?.segmentIndex == entry.segmentIndex {
                segments[segments.count - 1].append(entry)
            } else {
                segments.append([entry])
            }
        }

        var spikes: [DetectedSpike] = []

        for segment in segments {
            let geoEntries = segment.filter { $0.point.coordinate != nil }
            guard geoEntries.count >= 3 else { continue }

            var stepDistances: [Double] = []
            var speeds: [Double] = []
            stepDistances.reserveCapacity(geoEntries.count)
            speeds.reserveCapacity(geoEntries.count)

            for idx in 1..<geoEntries.count {
                if let c0 = geoEntries[idx - 1].point.coordinate,
                   let c1 = geoEntries[idx].point.coordinate {
                    let d = TrackAnalytics.haversineDistance(from: c0, to: c1)
                    if d > 0.1 { stepDistances.append(d) }
                    if let t0 = geoEntries[idx - 1].point.timestamp,
                       let t1 = geoEntries[idx].point.timestamp {
                        let dt = t1.timeIntervalSince(t0)
                        if dt > 0.2 {
                            let s = d / dt
                            if s.isFinite && s > 0.1 { speeds.append(s) }
                        }
                    }
                }
            }

            let medianStep = max(5.0, median(of: stepDistances) ?? 10.0)
            let medianSpeed = max(1.0, median(of: speeds) ?? 4.0)
            let detourThreshold = max(40.0, medianStep * 4.5)
            let endpointThreshold = max(80.0, medianStep * 6.0)
            let speedThreshold = max(45.0, medianSpeed * 5.0)

            var flaggedGeoIndices = Set<Int>()

            // 1. Check start endpoint glitch
            if let c0 = geoEntries[0].point.coordinate,
               let c1 = geoEntries[1].point.coordinate {
                let d01 = TrackAnalytics.haversineDistance(from: c0, to: c1)
                if d01 > endpointThreshold {
                    flaggedGeoIndices.insert(0)
                    spikes.append(
                        DetectedSpike(
                            id: geoEntries[0].id,
                            flatIndex: geoEntries[0].flatIndex,
                            jumpMeters: d01,
                            reason: "Start jump (\(Int(d01.rounded())) m)"
                        )
                    )
                }
            }

            // 2. Check interior points for detour spikes & impossible speeds
            for idx in 1..<(geoEntries.count - 1) {
                guard let prevCoord = geoEntries[idx - 1].point.coordinate,
                      let currCoord = geoEntries[idx].point.coordinate,
                      let nextCoord = geoEntries[idx + 1].point.coordinate else {
                    continue
                }

                let dPrev = TrackAnalytics.haversineDistance(from: prevCoord, to: currCoord)
                let dNext = TrackAnalytics.haversineDistance(from: currCoord, to: nextCoord)
                let dDirect = TrackAnalytics.haversineDistance(from: prevCoord, to: nextCoord)

                // Classic single-point GPS spike: jumps far off the path and snaps right back
                if dPrev > detourThreshold && dNext > detourThreshold && dDirect < 0.45 * (dPrev + dNext) {
                    let jump = max(dPrev, dNext)
                    flaggedGeoIndices.insert(idx)
                    spikes.append(
                        DetectedSpike(
                            id: geoEntries[idx].id,
                            flatIndex: geoEntries[idx].flatIndex,
                            jumpMeters: jump,
                            reason: "Detour spike (\(Int(jump.rounded())) m)"
                        )
                    )
                    continue
                }

                // Speed anomaly (catches multi-point excursions), avoiding flagging the innocent return point
                if let speed = geoEntries[idx].impliedSpeedFromPrevious,
                   speed > speedThreshold,
                   dPrev > max(45.0, medianStep * 4.0) {
                    var isReturnFromPreviousSpike = false
                    if flaggedGeoIndices.contains(idx - 1) {
                        if idx == 1 {
                            if dNext < max(40.0, medianStep * 3.5) {
                                isReturnFromPreviousSpike = true
                            }
                        } else if idx >= 2,
                                  let prevGoodCoord = geoEntries[idx - 2].point.coordinate {
                            let dFromGood = TrackAnalytics.haversineDistance(from: prevGoodCoord, to: currCoord)
                            if dFromGood < max(40.0, medianStep * 3.5) {
                                isReturnFromPreviousSpike = true
                            }
                        }
                    }

                    if !isReturnFromPreviousSpike {
                        flaggedGeoIndices.insert(idx)
                        let kmh = Int((speed * 3.6).rounded())
                        spikes.append(
                            DetectedSpike(
                                id: geoEntries[idx].id,
                                flatIndex: geoEntries[idx].flatIndex,
                                jumpMeters: dPrev,
                                reason: "Speed spike (\(kmh) km/h)"
                            )
                        )
                    }
                }
            }

            // 3. Check end endpoint glitch
            let lastIdx = geoEntries.count - 1
            if !flaggedGeoIndices.contains(lastIdx - 1),
               let cPrev = geoEntries[lastIdx - 1].point.coordinate,
               let cLast = geoEntries[lastIdx].point.coordinate {
                let dLast = TrackAnalytics.haversineDistance(from: cPrev, to: cLast)
                if dLast > endpointThreshold {
                    flaggedGeoIndices.insert(lastIdx)
                    spikes.append(
                        DetectedSpike(
                            id: geoEntries[lastIdx].id,
                            flatIndex: geoEntries[lastIdx].flatIndex,
                            jumpMeters: dLast,
                            reason: "End jump (\(Int(dLast.rounded())) m)"
                        )
                    )
                }
            }
        }

        return spikes.sorted { $0.flatIndex < $1.flatIndex }
    }

    // MARK: - Edit Operations

    /// Moves a single point at `flatIndex` in the target track(s) or route to `coordinate`
    /// while preserving elevation, timestamp, telemetry, and raw XML extensions.
    @discardableResult
    public static func movePoint(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        at flatIndex: Int,
        to coordinate: TrackCoordinate
    ) -> Bool {
        guard flatIndex >= 0 else { return false }

        switch target {
        case .allTracks:
            guard let loc = locateTrackPoint(in: document.tracks, flatIndex: flatIndex) else { return false }
            document.tracks[loc.trackIndex].segments[loc.segmentIndex].points[loc.pointIndex].coordinate = coordinate
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }),
                  let loc = locatePoint(in: document.tracks[tIdx].segments, flatIndex: flatIndex) else { return false }
            document.tracks[tIdx].segments[loc.segmentIndex].points[loc.pointIndex].coordinate = coordinate
            recomputeDerivedMetrics(in: &document)
            return true

        case .route(let id):
            guard let rIdx = document.routes.firstIndex(where: { $0.id == id }) else { return false }
            guard flatIndex < document.routes[rIdx].points.count else { return false }
            document.routes[rIdx].points[flatIndex].coordinate = coordinate
            recomputeDerivedMetrics(in: &document)
            return true
        }
    }

    /// Deletes a single point at `flatIndex` from the target track(s) or route and recalculates derived metrics.
    @discardableResult
    public static func deletePoint(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        at flatIndex: Int
    ) -> Bool {
        guard flatIndex >= 0 else { return false }

        switch target {
        case .allTracks:
            guard let loc = locateTrackPoint(in: document.tracks, flatIndex: flatIndex) else { return false }
            document.tracks[loc.trackIndex].segments[loc.segmentIndex].points.remove(at: loc.pointIndex)
            document.tracks[loc.trackIndex].segments.removeAll { $0.points.isEmpty }
            document.tracks.removeAll { $0.segments.isEmpty }
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }),
                  let loc = locatePoint(in: document.tracks[tIdx].segments, flatIndex: flatIndex) else { return false }
            document.tracks[tIdx].segments[loc.segmentIndex].points.remove(at: loc.pointIndex)
            document.tracks[tIdx].segments.removeAll { $0.points.isEmpty }
            recomputeDerivedMetrics(in: &document)
            return true

        case .route(let id):
            guard let rIdx = document.routes.firstIndex(where: { $0.id == id }) else { return false }
            guard flatIndex < document.routes[rIdx].points.count else { return false }
            document.routes[rIdx].points.remove(at: flatIndex)
            recomputeDerivedMetrics(in: &document)
            return true
        }
    }

    /// Trims the target track(s) or route to keep only points whose flat indices fall within `range`.
    /// Preserves existing `<trk>` and `<trkseg>` boundaries inside the kept range.
    @discardableResult
    public static func keepRange(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        range: ClosedRange<Int>
    ) -> Bool {
        switch target {
        case .allTracks:
            let total = document.tracks.reduce(0) { $0 + $1.allPoints.count }
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))
            if clampedLower == 0 && clampedUpper == total - 1 { return false }

            var newTracks: [Track] = []
            var cursor = 0
            for var track in document.tracks {
                var newSegments: [TrackSegment] = []
                for var seg in track.segments {
                    var kept: [TrackPoint] = []
                    for pt in seg.points {
                        if cursor >= clampedLower && cursor <= clampedUpper {
                            kept.append(pt)
                        }
                        cursor += 1
                    }
                    if !kept.isEmpty {
                        seg.points = kept
                        newSegments.append(seg)
                    }
                }
                if !newSegments.isEmpty {
                    track.segments = newSegments
                    newTracks.append(track)
                }
            }
            document.tracks = newTracks
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }) else { return false }
            let total = document.tracks[tIdx].allPoints.count
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))
            if clampedLower == 0 && clampedUpper == total - 1 { return false }

            var newSegments: [TrackSegment] = []
            var cursor = 0
            for var seg in document.tracks[tIdx].segments {
                var kept: [TrackPoint] = []
                for pt in seg.points {
                    if cursor >= clampedLower && cursor <= clampedUpper {
                        kept.append(pt)
                    }
                    cursor += 1
                }
                if !kept.isEmpty {
                    seg.points = kept
                    newSegments.append(seg)
                }
            }
            document.tracks[tIdx].segments = newSegments
            recomputeDerivedMetrics(in: &document)
            return true

        case .route(let id):
            guard let rIdx = document.routes.firstIndex(where: { $0.id == id }) else { return false }
            let total = document.routes[rIdx].points.count
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))
            if clampedLower == 0 && clampedUpper == total - 1 { return false }

            document.routes[rIdx].points = Array(document.routes[rIdx].points[clampedLower...clampedUpper])
            recomputeDerivedMetrics(in: &document)
            return true
        }
    }

    /// Deletes all points in `range` from the target track(s) or route.
    /// In `.splitSegment` mode for tracks, cutting a middle section within a segment splits it into two `<trkseg>`s.
    /// In `.bridgeGap` mode, cutting across a gap between segments or tracks bridges the surviving sides together.
    @discardableResult
    public static func cutRange(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        range: ClosedRange<Int>,
        mode: CutRangeMode = .bridgeGap
    ) -> Bool {
        switch target {
        case .allTracks:
            let total = document.tracks.reduce(0) { $0 + $1.allPoints.count }
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))

            var newTracks: [Track] = []
            var cursor = 0
            var preCutSegRef: (trackIdx: Int, segIdx: Int)?
            var postCutSegRef: (trackIdx: Int, segIdx: Int)?
            var cutCompletedInSingleSegment = false

            for var track in document.tracks {
                var newSegments: [TrackSegment] = []
                let outTrackIdx = newTracks.count

                for seg in track.segments {
                    var beforeCut: [TrackPoint] = []
                    var afterCut: [TrackPoint] = []
                    var sawCutInSegment = false

                    for pt in seg.points {
                        if cursor >= clampedLower && cursor <= clampedUpper {
                            sawCutInSegment = true
                        } else if cursor < clampedLower {
                            beforeCut.append(pt)
                        } else {
                            afterCut.append(pt)
                        }
                        cursor += 1
                    }

                    if sawCutInSegment && !beforeCut.isEmpty && !afterCut.isEmpty {
                        cutCompletedInSingleSegment = true
                        if mode == .splitSegment {
                            var firstSeg = seg
                            firstSeg.points = beforeCut
                            let secondSeg = TrackSegment(points: afterCut)
                            newSegments.append(firstSeg)
                            newSegments.append(secondSeg)
                        } else {
                            var updatedSeg = seg
                            updatedSeg.points = beforeCut + afterCut
                            newSegments.append(updatedSeg)
                        }
                    } else if !beforeCut.isEmpty {
                        var updatedSeg = seg
                        updatedSeg.points = beforeCut
                        let outSegIdx = newSegments.count
                        newSegments.append(updatedSeg)
                        preCutSegRef = (outTrackIdx, outSegIdx)
                    } else if !afterCut.isEmpty {
                        var updatedSeg = seg
                        updatedSeg.points = afterCut
                        let outSegIdx = newSegments.count
                        newSegments.append(updatedSeg)
                        if postCutSegRef == nil {
                            postCutSegRef = (outTrackIdx, outSegIdx)
                        }
                    }
                }

                if !newSegments.isEmpty {
                    track.segments = newSegments
                    newTracks.append(track)
                }
            }

            if mode == .bridgeGap,
               !cutCompletedInSingleSegment,
               let pre = preCutSegRef,
               let post = postCutSegRef,
               (pre.trackIdx != post.trackIdx || pre.segIdx != post.segIdx) {
                let trailing = newTracks[post.trackIdx].segments.remove(at: post.segIdx)
                newTracks[pre.trackIdx].segments[pre.segIdx].points.append(contentsOf: trailing.points)
                newTracks[pre.trackIdx].segments[pre.segIdx].rawXMLChildren.append(contentsOf: trailing.rawXMLChildren)
                if newTracks[post.trackIdx].segments.isEmpty {
                    newTracks.remove(at: post.trackIdx)
                }
            }

            document.tracks = newTracks
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }) else { return false }
            let total = document.tracks[tIdx].allPoints.count
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))

            var newSegments: [TrackSegment] = []
            var cursor = 0
            var preCutSegIdx: Int?
            var postCutSegIdx: Int?
            var cutCompletedInSingleSegment = false

            for seg in document.tracks[tIdx].segments {
                var beforeCut: [TrackPoint] = []
                var afterCut: [TrackPoint] = []
                var sawCutInSegment = false

                for pt in seg.points {
                    if cursor >= clampedLower && cursor <= clampedUpper {
                        sawCutInSegment = true
                    } else if cursor < clampedLower {
                        beforeCut.append(pt)
                    } else {
                        afterCut.append(pt)
                    }
                    cursor += 1
                }

                if sawCutInSegment && !beforeCut.isEmpty && !afterCut.isEmpty {
                    cutCompletedInSingleSegment = true
                    if mode == .splitSegment {
                        var firstSeg = seg
                        firstSeg.points = beforeCut
                        let secondSeg = TrackSegment(points: afterCut)
                        newSegments.append(firstSeg)
                        newSegments.append(secondSeg)
                    } else {
                        var updatedSeg = seg
                        updatedSeg.points = beforeCut + afterCut
                        newSegments.append(updatedSeg)
                    }
                } else if !beforeCut.isEmpty {
                    var updatedSeg = seg
                    updatedSeg.points = beforeCut
                    preCutSegIdx = newSegments.count
                    newSegments.append(updatedSeg)
                } else if !afterCut.isEmpty {
                    var updatedSeg = seg
                    updatedSeg.points = afterCut
                    if postCutSegIdx == nil {
                        postCutSegIdx = newSegments.count
                    }
                    newSegments.append(updatedSeg)
                }
            }

            if mode == .bridgeGap,
               !cutCompletedInSingleSegment,
               let pre = preCutSegIdx,
               let post = postCutSegIdx,
               pre != post {
                let trailing = newSegments.remove(at: post)
                newSegments[pre].points.append(contentsOf: trailing.points)
                newSegments[pre].rawXMLChildren.append(contentsOf: trailing.rawXMLChildren)
            }

            document.tracks[tIdx].segments = newSegments
            recomputeDerivedMetrics(in: &document)
            return true

        case .route(let id):
            guard let rIdx = document.routes.firstIndex(where: { $0.id == id }) else { return false }
            let total = document.routes[rIdx].points.count
            guard total > 0 else { return false }
            let clampedLower = max(0, min(range.lowerBound, total - 1))
            let clampedUpper = max(clampedLower, min(range.upperBound, total - 1))

            document.routes[rIdx].points.removeSubrange(clampedLower...clampedUpper)
            recomputeDerivedMetrics(in: &document)
            return true
        }
    }

    /// Updates the specified telemetry metric (in canonical SI units) for the point at `flatIndex`,
    /// keeping GPX `<extensions>` XML nodes synchronized so edits persist on save.
    @discardableResult
    public static func setMetricValue(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        at flatIndex: Int,
        metric: TelemetryMetric,
        rawValue: Double
    ) -> Bool {
        guard flatIndex >= 0, rawValue.isFinite else { return false }

        switch target {
        case .allTracks:
            guard let loc = locateTrackPoint(in: document.tracks, flatIndex: flatIndex) else { return false }
            applyMetric(metric, rawValue: rawValue, to: &document.tracks[loc.trackIndex].segments[loc.segmentIndex].points[loc.pointIndex])
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }),
                  let loc = locatePoint(in: document.tracks[tIdx].segments, flatIndex: flatIndex) else { return false }
            applyMetric(metric, rawValue: rawValue, to: &document.tracks[tIdx].segments[loc.segmentIndex].points[loc.pointIndex])
            return true

        case .route(let id):
            guard let rIdx = document.routes.firstIndex(where: { $0.id == id }) else { return false }
            guard flatIndex < document.routes[rIdx].points.count else { return false }
            applyMetric(metric, rawValue: rawValue, to: &document.routes[rIdx].points[flatIndex])
            return true
        }
    }

    /// Combines two adjacent segments (`secondSegmentIndex - 1` and `secondSegmentIndex`) across either
    /// a single track or all tracks, removing the gap between them and recalculating derived metrics.
    @discardableResult
    public static func mergeAdjacentSegments(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget,
        secondSegmentIndex: Int
    ) -> Bool {
        switch target {
        case .allTracks:
            var locations: [(trackIdx: Int, segIdx: Int)] = []
            for tIdx in document.tracks.indices {
                for sIdx in document.tracks[tIdx].segments.indices where !document.tracks[tIdx].segments[sIdx].points.isEmpty {
                    locations.append((tIdx, sIdx))
                }
            }
            guard secondSegmentIndex >= 1, secondSegmentIndex < locations.count else { return false }
            let firstLoc = locations[secondSegmentIndex - 1]
            let secondLoc = locations[secondSegmentIndex]

            let second = document.tracks[secondLoc.trackIdx].segments.remove(at: secondLoc.segIdx)
            document.tracks[firstLoc.trackIdx].segments[firstLoc.segIdx].points.append(contentsOf: second.points)
            document.tracks[firstLoc.trackIdx].segments[firstLoc.segIdx].rawXMLChildren.append(contentsOf: second.rawXMLChildren)

            if document.tracks[secondLoc.trackIdx].segments.allSatisfy({ $0.points.isEmpty }) {
                document.tracks.remove(at: secondLoc.trackIdx)
            }
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }) else { return false }
            let nonEmptyIndices = document.tracks[tIdx].segments.indices.filter { !document.tracks[tIdx].segments[$0].points.isEmpty }
            guard secondSegmentIndex >= 1, secondSegmentIndex < nonEmptyIndices.count else { return false }
            let firstSegIdx = nonEmptyIndices[secondSegmentIndex - 1]
            let secondSegIdx = nonEmptyIndices[secondSegmentIndex]

            let second = document.tracks[tIdx].segments.remove(at: secondSegIdx)
            document.tracks[tIdx].segments[firstSegIdx].points.append(contentsOf: second.points)
            document.tracks[tIdx].segments[firstSegIdx].rawXMLChildren.append(contentsOf: second.rawXMLChildren)
            recomputeDerivedMetrics(in: &document)
            return true

        case .route:
            return false
        }
    }

    /// Combines all `<trkseg>` segments (and all `<trk>` tracks when `target == .allTracks`)
    /// into a single continuous track segment.
    @discardableResult
    public static func mergeAllSegments(
        in document: inout TrackDocumentModel,
        target: EditableSeriesTarget
    ) -> Bool {
        switch target {
        case .allTracks:
            let nonEmptySegments = document.tracks.flatMap { $0.segments }.filter { !$0.points.isEmpty }
            guard nonEmptySegments.count > 1,
                  let firstNonEmptyTrackIdx = document.tracks.firstIndex(where: { !$0.allPoints.isEmpty }) else {
                return false
            }

            var merged = nonEmptySegments[0]
            for seg in nonEmptySegments.dropFirst() {
                merged.points.append(contentsOf: seg.points)
                merged.rawXMLChildren.append(contentsOf: seg.rawXMLChildren)
            }
            var primaryTrack = document.tracks[firstNonEmptyTrackIdx]
            primaryTrack.segments = [merged]
            document.tracks = [primaryTrack]
            recomputeDerivedMetrics(in: &document)
            return true

        case .track(let id):
            guard let tIdx = document.tracks.firstIndex(where: { $0.id == id }) else { return false }
            let nonEmptySegments = document.tracks[tIdx].segments.filter { !$0.points.isEmpty }
            guard nonEmptySegments.count > 1 else { return false }

            var merged = nonEmptySegments[0]
            for seg in nonEmptySegments.dropFirst() {
                merged.points.append(contentsOf: seg.points)
                merged.rawXMLChildren.append(contentsOf: seg.rawXMLChildren)
            }
            document.tracks[tIdx].segments = [merged]
            recomputeDerivedMetrics(in: &document)
            return true

        case .route:
            return false
        }
    }

    private static func locatePoint(
        in segments: [TrackSegment],
        flatIndex: Int
    ) -> (segmentIndex: Int, pointIndex: Int)? {
        var remaining = flatIndex
        for sIdx in segments.indices {
            let count = segments[sIdx].points.count
            if remaining < count {
                return (sIdx, remaining)
            }
            remaining -= count
        }
        return nil
    }

    private static func locateTrackPoint(
        in tracks: [Track],
        flatIndex: Int
    ) -> (trackIndex: Int, segmentIndex: Int, pointIndex: Int)? {
        var remaining = flatIndex
        for tIdx in tracks.indices {
            for sIdx in tracks[tIdx].segments.indices {
                let count = tracks[tIdx].segments[sIdx].points.count
                if remaining < count {
                    return (tIdx, sIdx, remaining)
                }
                remaining -= count
            }
        }
        return nil
    }

    // MARK: - Split & Combine Files

    /// Returns the earliest timestamp across all track points, route points, or metadata in `document`.
    public static func earliestTimestamp(in document: TrackDocumentModel) -> Date? {
        let trackDates = document.allTrackPoints.compactMap(\.timestamp)
        if let earliest = trackDates.min() {
            return earliest
        }
        let routeDates = document.routes.flatMap(\.points).compactMap(\.timestamp)
        if let earliest = routeDates.min() {
            return earliest
        }
        return document.metadata.time
    }

    /// Splits `document` inclusively at `flatIndex` within `target`:
    /// `first` ends with the split point (`0...flatIndex`), and `second` starts with a fresh-ID copy
    /// of that exact same split point (`flatIndex...end`). Both halves preserve metadata and recompute
    /// derived distances and speeds cleanly.
    public static func splitDocument(
        _ document: TrackDocumentModel,
        target: EditableSeriesTarget,
        at flatIndex: Int
    ) -> TrackSplitResult? {
        let entries = points(in: document, target: target)
        guard entries.count >= 3, flatIndex >= 1, flatIndex <= entries.count - 2 else {
            return nil
        }

        var first = document
        var second = document

        guard keepRange(in: &first, target: target, range: 0...flatIndex),
              keepRange(in: &second, target: target, range: flatIndex...(entries.count - 1)) else {
            return nil
        }

        first.format = .gpx
        second.format = .gpx
        first.fitPreservation = nil
        second.fitPreservation = nil
        first.laps = []
        second.laps = []

        // Refresh IDs in the second document so the duplicated split point and containers never collide
        refreshIdentifiers(in: &second)

        let baseName: String
        if let fileName = document.fileName, !fileName.isEmpty {
            baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        } else {
            baseName = document.displayTitle
        }
        first.fileName = "\(baseName) - Part 1.gpx"
        second.fileName = "\(baseName) - Part 2.gpx"

        if let metaName = document.metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !metaName.isEmpty {
            first.metadata.name = "\(metaName) (Part 1)"
            second.metadata.name = "\(metaName) (Part 2)"
        }

        if let firstTime = earliestTimestamp(in: first) {
            first.metadata.time = firstTime
        }
        if let secondTime = earliestTimestamp(in: second) {
            second.metadata.time = secondTime
        }

        recomputeDerivedMetrics(in: &first)
        recomputeDerivedMetrics(in: &second)

        return TrackSplitResult(first: first, second: second)
    }

    /// Combines multiple `TrackDocumentModel`s (GPX or FIT) into a single GPX document in order.
    /// In `.singleContinuousSegment` mode, if a subsequent segment begins with an exact duplicate of
    /// the preceding segment's final point (e.g., from an inclusive split), the duplicate seam point
    /// is deduplicated automatically.
    public static func combineDocuments(
        _ documents: [TrackDocumentModel],
        mode: CombineTrackMode,
        name: String? = nil
    ) -> TrackDocumentModel? {
        guard let firstDoc = documents.first else { return nil }

        var combined = firstDoc
        combined.format = .gpx
        combined.fitPreservation = nil
        combined.laps = []

        var allTracks: [Track] = []
        var allRoutes: [Route] = []
        var allWaypoints: [Waypoint] = []
        var seenWaypointKeys: Set<String> = []

        for (docIndex, rawDoc) in documents.enumerated() {
            var doc = rawDoc
            if docIndex > 0 {
                refreshIdentifiers(in: &doc)
            }

            for var track in doc.tracks where !track.allPoints.isEmpty {
                track.colorIndex = allTracks.count
                allTracks.append(track)
            }

            for var route in doc.routes where !route.points.isEmpty {
                route.colorIndex = allRoutes.count
                allRoutes.append(route)
            }

            for wp in doc.waypoints {
                let key = "\(wp.name ?? "")|\(Int((wp.coordinate.latitude * 1_000_000).rounded()))|\(Int((wp.coordinate.longitude * 1_000_000).rounded()))"
                if seenWaypointKeys.insert(key).inserted {
                    allWaypoints.append(wp)
                }
            }
        }

        switch mode {
        case .separateTracks:
            combined.tracks = allTracks

        case .singleTrackSeparateSegments:
            let segments = allTracks.flatMap(\.segments).filter { !$0.points.isEmpty }
            if let firstTrack = allTracks.first, !segments.isEmpty {
                var mergedTrack = firstTrack
                mergedTrack.colorIndex = 0
                mergedTrack.segments = segments
                combined.tracks = [mergedTrack]
            } else {
                combined.tracks = []
            }

        case .singleContinuousSegment:
            let segments = allTracks.flatMap(\.segments).filter { !$0.points.isEmpty }
            if let firstTrack = allTracks.first, let firstSeg = segments.first {
                var mergedSeg = firstSeg
                for seg in segments.dropFirst() {
                    var incoming = seg.points
                    if let lastPrev = mergedSeg.points.last,
                       let firstNext = incoming.first,
                       pointsMatchAtSeam(lastPrev, firstNext) {
                        incoming.removeFirst()
                    }
                    mergedSeg.points.append(contentsOf: incoming)
                    mergedSeg.rawXMLChildren.append(contentsOf: seg.rawXMLChildren)
                }
                var mergedTrack = firstTrack
                mergedTrack.colorIndex = 0
                mergedTrack.segments = [mergedSeg]
                combined.tracks = [mergedTrack]
            } else {
                combined.tracks = []
            }
        }

        combined.routes = allRoutes
        combined.waypoints = allWaypoints

        if let customName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !customName.isEmpty {
            combined.metadata.name = customName
            if mode != .separateTracks, !combined.tracks.isEmpty,
               (combined.tracks[0].name?.isEmpty ?? true) {
                combined.tracks[0].name = customName
            }
        }

        if let earliest = earliestTimestamp(in: combined) {
            combined.metadata.time = earliest
        }

        recomputeDerivedMetrics(in: &combined)
        return combined
    }

    /// Inserts one or more incoming track documents at the `.start` or `.end` of `existing`,
    /// preserving `existing`'s filename, metadata, and GPX root preservation.
    public static func insertDocuments(
        _ incoming: [TrackDocumentModel],
        into existing: TrackDocumentModel,
        at position: TrackInsertPosition,
        mode: CombineTrackMode = .separateTracks
    ) -> TrackDocumentModel? {
        guard !incoming.isEmpty else { return nil }
        let ordered: [TrackDocumentModel]
        switch position {
        case .start:
            ordered = incoming + [existing]
        case .end:
            ordered = [existing] + incoming
        }
        guard var combined = combineDocuments(ordered, mode: mode, name: existing.metadata.name) else {
            return nil
        }
        // Always preserve the open document's identity, metadata, and GPX root XML
        combined.fileName = existing.fileName
        combined.metadata = existing.metadata
        if let earliest = earliestTimestamp(in: combined) {
            combined.metadata.time = earliest
        }
        combined.gpxPreservation = existing.gpxPreservation
        return combined
    }

    private static func refreshIdentifiers(in document: inout TrackDocumentModel) {
        document.tracks = document.tracks.map { track in
            let segments = track.segments.map { seg in
                TrackSegment(
                    id: UUID(),
                    points: seg.points.map(clonePointWithNewID),
                    rawXMLChildren: seg.rawXMLChildren
                )
            }
            return Track(
                id: UUID(),
                name: track.name,
                comment: track.comment,
                description: track.description,
                type: track.type,
                number: track.number,
                colorIndex: track.colorIndex,
                segments: segments,
                rawXMLChildren: track.rawXMLChildren
            )
        }
        document.routes = document.routes.map { route in
            Route(
                id: UUID(),
                name: route.name,
                comment: route.comment,
                description: route.description,
                type: route.type,
                number: route.number,
                colorIndex: route.colorIndex,
                points: route.points.map(clonePointWithNewID),
                rawXMLChildren: route.rawXMLChildren
            )
        }
        document.waypoints = document.waypoints.map { wp in
            Waypoint(
                id: UUID(),
                coordinate: wp.coordinate,
                elevation: wp.elevation,
                timestamp: wp.timestamp,
                name: wp.name,
                comment: wp.comment,
                description: wp.description,
                symbol: wp.symbol,
                type: wp.type,
                distance: wp.distance,
                rawXMLChildren: wp.rawXMLChildren,
                extraAttributes: wp.extraAttributes
            )
        }
    }

    private static func clonePointWithNewID(_ pt: TrackPoint) -> TrackPoint {
        TrackPoint(
            id: UUID(),
            coordinate: pt.coordinate,
            elevation: pt.elevation,
            timestamp: pt.timestamp,
            distance: pt.distance,
            speed: pt.speed,
            heartRate: pt.heartRate,
            cadence: pt.cadence,
            power: pt.power,
            temperature: pt.temperature,
            course: pt.course,
            name: pt.name,
            comment: pt.comment,
            description: pt.description,
            symbol: pt.symbol,
            rawXMLChildren: pt.rawXMLChildren,
            extraAttributes: pt.extraAttributes
        )
    }

    private static func pointsMatchAtSeam(_ a: TrackPoint, _ b: TrackPoint) -> Bool {
        guard a.coordinate == b.coordinate,
              a.timestamp == b.timestamp else {
            return false
        }
        switch (a.elevation, b.elevation) {
        case (nil, nil):
            return true
        case (let ea?, let eb?):
            return abs(ea - eb) < 0.001
        default:
            return false
        }
    }

    /// Recomputes cumulative distances and derived speeds across all tracks and routes after editing.
    /// Points with an explicit `<speed>` extension node preserve their user-edited speed.
    public static func recomputeDerivedMetrics(in document: inout TrackDocumentModel) {
        for tIdx in document.tracks.indices {
            for sIdx in document.tracks[tIdx].segments.indices {
                for pIdx in document.tracks[tIdx].segments[sIdx].points.indices {
                    document.tracks[tIdx].segments[sIdx].points[pIdx].distance = nil
                    if !hasExplicitSpeedNode(in: document.tracks[tIdx].segments[sIdx].points[pIdx].rawXMLChildren) {
                        document.tracks[tIdx].segments[sIdx].points[pIdx].speed = nil
                    }
                }
            }
        }
        for rIdx in document.routes.indices {
            for pIdx in document.routes[rIdx].points.indices {
                document.routes[rIdx].points[pIdx].distance = nil
                if !hasExplicitSpeedNode(in: document.routes[rIdx].points[pIdx].rawXMLChildren) {
                    document.routes[rIdx].points[pIdx].speed = nil
                }
            }
        }
        TrackAnalytics.populateDerivedMetrics(tracks: &document.tracks, routes: &document.routes)
    }

    // MARK: - Private Helpers

    private static func applyMetric(_ metric: TelemetryMetric, rawValue: Double, to point: inout TrackPoint) {
        switch metric {
        case .elevation:
            point.elevation = (rawValue * 100.0).rounded() / 100.0
        case .speed:
            let clamped = max(0.0, rawValue)
            point.speed = clamped
            let text = formatMetricNumber(clamped, maxFractionDigits: 3)
            syncExtensionLeaf(
                in: &point.rawXMLChildren,
                matchingLocalNames: ["speed"],
                insertTagName: "speed",
                valueText: text,
                insertIfMissing: true
            )
        case .heartRate:
            let bpm = max(0, Int(rawValue.rounded()))
            point.heartRate = bpm
            syncExtensionLeaf(
                in: &point.rawXMLChildren,
                matchingLocalNames: ["hr", "heartrate", "heart_rate"],
                insertTagName: "gpxtpx:hr",
                valueText: "\(bpm)",
                insertIfMissing: hasExtensionsContainer(in: point.rawXMLChildren)
            )
        case .cadence:
            let cad = max(0, Int(rawValue.rounded()))
            point.cadence = cad
            syncExtensionLeaf(
                in: &point.rawXMLChildren,
                matchingLocalNames: ["cad", "cadence"],
                insertTagName: "gpxtpx:cad",
                valueText: "\(cad)",
                insertIfMissing: hasExtensionsContainer(in: point.rawXMLChildren)
            )
        case .power:
            let watts = max(0, Int(rawValue.rounded()))
            point.power = watts
            syncExtensionLeaf(
                in: &point.rawXMLChildren,
                matchingLocalNames: ["power", "watts", "powerinwatts"],
                insertTagName: "power",
                valueText: "\(watts)",
                insertIfMissing: hasExtensionsContainer(in: point.rawXMLChildren)
            )
        case .temperature:
            let rounded = (rawValue * 10.0).rounded() / 10.0
            point.temperature = rounded
            let text = formatMetricNumber(rounded, maxFractionDigits: 1)
            syncExtensionLeaf(
                in: &point.rawXMLChildren,
                matchingLocalNames: ["atemp", "temp", "temperature"],
                insertTagName: "gpxtpx:atemp",
                valueText: text,
                insertIfMissing: hasExtensionsContainer(in: point.rawXMLChildren)
            )
        }
    }

    private static func localTagName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...]).lowercased()
        }
        return name.lowercased()
    }

    private static func hasExtensionsContainer(in nodes: [XMLNode]) -> Bool {
        nodes.contains { localTagName($0.name) == "extensions" }
    }

    private static func hasExplicitSpeedNode(in nodes: [XMLNode]) -> Bool {
        for node in nodes {
            if localTagName(node.name) == "speed" { return true }
            if hasExplicitSpeedNode(in: node.children) { return true }
        }
        return false
    }

    private static func syncExtensionLeaf(
        in rawChildren: inout [XMLNode],
        matchingLocalNames: Set<String>,
        insertTagName: String,
        valueText: String,
        insertIfMissing: Bool
    ) {
        if updateMatchingLeaf(in: &rawChildren, matchingLocalNames: matchingLocalNames, valueText: valueText) {
            return
        }
        guard insertIfMissing else { return }

        let leafName: String
        if let extIdx = rawChildren.firstIndex(where: { localTagName($0.name) == "extensions" }) {
            if insertTagName.hasPrefix("gpxtpx:"),
               let tpxIdx = rawChildren[extIdx].children.firstIndex(where: { localTagName($0.name) == "trackpointextension" }) {
                rawChildren[extIdx].children[tpxIdx].children.append(XMLNode(name: insertTagName, text: valueText))
            } else {
                leafName = localTagName(insertTagName)
                rawChildren[extIdx].children.append(XMLNode(name: leafName, text: valueText))
            }
        } else {
            leafName = localTagName(insertTagName)
            rawChildren.append(XMLNode(name: "extensions", children: [XMLNode(name: leafName, text: valueText)]))
        }
    }

    @discardableResult
    private static func updateMatchingLeaf(
        in nodes: inout [XMLNode],
        matchingLocalNames: Set<String>,
        valueText: String
    ) -> Bool {
        for idx in nodes.indices {
            if matchingLocalNames.contains(localTagName(nodes[idx].name)) && nodes[idx].children.isEmpty {
                nodes[idx].text = valueText
                return true
            }
            if updateMatchingLeaf(in: &nodes[idx].children, matchingLocalNames: matchingLocalNames, valueText: valueText) {
                return true
            }
        }
        return false
    }

    private static func formatMetricNumber(_ value: Double, maxFractionDigits: Int) -> String {
        let normalized = (value == 0) ? 0.0 : value
        var formatted = String(format: "%.\(maxFractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), normalized)
        if formatted.contains(".") {
            while formatted.last == "0" { formatted.removeLast() }
            if formatted.last == "." { formatted.removeLast() }
        }
        return formatted == "-0" ? "0" : formatted
    }

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }
}
