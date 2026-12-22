//
//  TrackInspectorView.swift
//  Track Editor
//

import SwiftUI
import TrackCore

struct TrackInspectorView: View {
    let model: TrackDocumentModel
    let stats: TrackStatistics
    let unitPreference: UnitPreference

    @Binding var visibleTrackIDs: Set<UUID>
    @Binding var visibleRouteIDs: Set<UUID>
    @Binding var showWaypoints: Bool
    @Binding var selectedWaypointID: UUID?
    @Binding var selectedLapID: UUID?

    let onFocusTrack: (Track) -> Void
    let onFocusRoute: (Route) -> Void
    let onFocusWaypoint: (Waypoint) -> Void
    let onFocusLap: (LapSummary) -> Void

    private let statColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        List {
            headerSection
            summarySection

            if !model.tracks.isEmpty {
                tracksSection
            }

            if !model.routes.isEmpty {
                routesSection
            }

            if !model.laps.isEmpty {
                lapsSection
            }

            if !model.waypoints.isEmpty {
                waypointsSection
            }

            metadataAndDiagnosticsSection
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #endif
    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(model.displayTitle)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer()
                    Text(model.format == .gpx ? "GPX" : "FIT")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }

                if let subtitle = subtitleLine {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let time = model.metadata.time {
                    Text(time.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var subtitleLine: String? {
        let parts = [model.metadata.sport, model.metadata.subSport, model.metadata.manufacturer ?? model.metadata.creator]
            .compactMap { $0 }
            .filter { !$0.isEmpty && $0 != "Generic" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var summarySection: some View {
        Section {
            LazyVGrid(columns: statColumns, spacing: 10) {
                if let distance = stats.totalDistance {
                    StatTile(
                        title: "Distance",
                        value: TrackFormatter.distance(distance, units: unitPreference),
                        icon: "point.topleft.down.to.point.bottomright.curvepath"
                    )
                }

                if let moving = stats.movingDuration, moving > 0 {
                    StatTile(
                        title: "Moving Time",
                        value: TrackFormatter.duration(moving),
                        icon: "timer"
                    )
                } else if let elapsed = stats.elapsedDuration, elapsed > 0 {
                    StatTile(
                        title: "Duration",
                        value: TrackFormatter.duration(elapsed),
                        icon: "clock"
                    )
                }

                if let elapsed = stats.elapsedDuration, let moving = stats.movingDuration, abs(elapsed - moving) > 5 {
                    StatTile(
                        title: "Elapsed Time",
                        value: TrackFormatter.duration(elapsed),
                        icon: "clock"
                    )
                }

                if let gain = stats.elevationGain {
                    StatTile(
                        title: "Elev. Gain",
                        value: TrackFormatter.elevation(gain, units: unitPreference),
                        icon: "arrow.up.right"
                    )
                }

                if let loss = stats.elevationLoss {
                    StatTile(
                        title: "Elev. Loss",
                        value: TrackFormatter.elevation(loss, units: unitPreference),
                        icon: "arrow.down.right"
                    )
                }

                if let maxEle = stats.maxElevation {
                    StatTile(
                        title: "Max Elev.",
                        value: TrackFormatter.elevation(maxEle, units: unitPreference),
                        icon: "mountain.2"
                    )
                }

                if let avgSpeed = stats.averageSpeed {
                    StatTile(
                        title: "Avg Speed",
                        value: TrackFormatter.speed(avgSpeed, units: unitPreference),
                        icon: "speedometer"
                    )
                }

                if let maxSpeed = stats.maxSpeed {
                    StatTile(
                        title: "Max Speed",
                        value: TrackFormatter.speed(maxSpeed, units: unitPreference),
                        icon: "gauge.with.needle.fill"
                    )
                }

                if let avgHR = stats.averageHeartRate {
                    let maxSuffix = stats.maxHeartRate.map { " / \($0)" } ?? ""
                    StatTile(
                        title: "Heart Rate",
                        value: "\(avgHR)\(maxSuffix) bpm",
                        icon: "heart.fill"
                    )
                }

                if let avgCad = stats.averageCadence {
                    StatTile(
                        title: "Avg Cadence",
                        value: "\(avgCad) rpm",
                        icon: "figure.run"
                    )
                }

                if let avgPwr = stats.averagePower {
                    let maxSuffix = stats.maxPower.map { " / \($0)" } ?? ""
                    StatTile(
                        title: "Power",
                        value: "\(avgPwr)\(maxSuffix) W",
                        icon: "bolt.fill"
                    )
                }

                if let minT = stats.minTemperature, let maxT = stats.maxTemperature {
                    let val = abs(maxT - minT) < 0.5
                        ? TrackFormatter.temperature(maxT, units: unitPreference)
                        : "\(TrackFormatter.temperature(minT, units: unitPreference))–\(TrackFormatter.temperature(maxT, units: unitPreference))"
                    StatTile(title: "Temp", value: val, icon: "thermometer.medium")
                }

                if let calories = stats.totalCalories, calories > 0 {
                    StatTile(title: "Calories", value: "\(calories) kcal", icon: "flame.fill")
                }
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
            .listRowBackground(Color.clear)
        } header: {
            HStack {
                Text(selectedLapID != nil ? "Lap Summary" : "Summary")
                Spacer()
                Text(stats.source.badgeTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var tracksSection: some View {
        Section("Tracks (\(model.tracks.count))") {
            ForEach(model.tracks) { track in
                let isVisible = visibleTrackIDs.contains(track.id)
                HStack(spacing: 8) {
                    Button {
                        if isVisible {
                            visibleTrackIDs.remove(track.id)
                        } else {
                            visibleTrackIDs.insert(track.id)
                        }
                    } label: {
                        Image(systemName: isVisible ? "eye.fill" : "eye.slash")
                            .foregroundStyle(isVisible ? TrackColorPalette.color(for: track.colorIndex) : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayName)
                            .font(.subheadline)
                            .lineLimit(1)
                            .foregroundStyle(isVisible ? .primary : .secondary)
                        Text("\(track.allPoints.count.formatted()) pts · \(track.segments.count) seg")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        if !isVisible { visibleTrackIDs.insert(track.id) }
                        onFocusTrack(track)
                    } label: {
                        Image(systemName: "scope")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Zoom to Track")
                }
            }
        }
    }

    private var routesSection: some View {
        Section("Routes (\(model.routes.count))") {
            ForEach(model.routes) { route in
                let isVisible = visibleRouteIDs.contains(route.id)
                HStack(spacing: 8) {
                    Button {
                        if isVisible {
                            visibleRouteIDs.remove(route.id)
                        } else {
                            visibleRouteIDs.insert(route.id)
                        }
                    } label: {
                        Image(systemName: isVisible ? "eye.fill" : "eye.slash")
                            .foregroundStyle(isVisible ? TrackColorPalette.routeColor(for: route.colorIndex) : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.displayName)
                            .font(.subheadline)
                            .lineLimit(1)
                            .foregroundStyle(isVisible ? .primary : .secondary)
                        Text("\(route.points.count.formatted()) route points")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        if !isVisible { visibleRouteIDs.insert(route.id) }
                        onFocusRoute(route)
                    } label: {
                        Image(systemName: "scope")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Zoom to Route")
                }
            }
        }
    }

    private var lapsSection: some View {
        Section {
            ForEach(model.laps) { lap in
                let isSelected = (selectedLapID == lap.id)
                Button {
                    if isSelected {
                        selectedLapID = nil
                    } else {
                        selectedLapID = lap.id
                        onFocusLap(lap)
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lap.displayName)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            HStack(spacing: 8) {
                                if let d = lap.totalDistance {
                                    Text(TrackFormatter.distance(d, units: unitPreference))
                                }
                                if let t = lap.totalTimerTime ?? lap.totalElapsedTime {
                                    Text(TrackFormatter.duration(t))
                                }
                                if let hr = lap.averageHeartRate {
                                    Text("\(hr) bpm")
                                }
                            }
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            HStack {
                Text("Laps (\(model.laps.count))")
                Spacer()
                if selectedLapID != nil {
                    Button("Show All") {
                        selectedLapID = nil
                    }
                    .font(.caption2)
                }
            }
        }
    }

    private var waypointsSection: some View {
        Section {
            Toggle("Show Waypoints", isOn: $showWaypoints)
                .font(.subheadline)

            if showWaypoints {
                ForEach(model.waypoints) { wp in
                    let isSelected = (selectedWaypointID == wp.id)
                    Button {
                        selectedWaypointID = wp.id
                        onFocusWaypoint(wp)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "mappin.circle.fill")
                                .foregroundStyle(isSelected ? Color.accentColor : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(wp.displayName)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                if let ele = wp.elevation {
                                    Text(TrackFormatter.elevation(ele, units: unitPreference))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else if let desc = wp.description ?? wp.comment, !desc.isEmpty {
                                    Text(desc)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("Waypoints (\(model.waypoints.count))")
        }
    }

    private var metadataAndDiagnosticsSection: some View {
        Section("File Info") {
            LabeledContent("Format", value: model.format.displayName)
            LabeledContent("Points", value: model.allTrackPoints.count.formatted())

            if let fit = model.fitPreservation {
                LabeledContent("FIT Messages", value: fit.messages.count.formatted())
                if fit.chainedFileCount > 1 {
                    LabeledContent("Chained Files", value: "\(fit.chainedFileCount)")
                }
                if !fit.fieldDescriptions.isEmpty {
                    LabeledContent("Developer Fields", value: "\(fit.fieldDescriptions.count)")
                }
            }

            if let gpx = model.gpxPreservation {
                if let version = gpx.version {
                    LabeledContent("GPX Version", value: version)
                }
                if !gpx.unrecognizedRootChildren.isEmpty {
                    LabeledContent("Preserved XML Nodes", value: "\(gpx.unrecognizedRootChildren.count)")
                }
            }

            if !model.warnings.isEmpty {
                ForEach(model.warnings) { warning in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(warning.message)
                                .font(.caption)
                            if let detail = warning.detail {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
