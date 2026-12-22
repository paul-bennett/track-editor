//
//  TrackFileDocument.swift
//  Track Editor
//

import SwiftUI
import TrackCore
import UniformTypeIdentifiers

struct TrackFileDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        UTType.supportedTrackTypes
    }

    static var writableContentTypes: [UTType] {
        [.gpx]
    }

    var model: TrackDocumentModel

    init() {
        self.model = TrackDocumentModel(format: .gpx, fileName: "Untitled.gpx")
    }

    init(model: TrackDocumentModel) {
        self.model = model
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.model = try TrackParser.parse(
            data: data,
            fileName: configuration.file.filename,
            contentType: configuration.contentType
        )
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard configuration.contentType.conforms(to: .gpx) else {
            throw CocoaError(.fileWriteUnsupportedScheme)
        }
        let data = GPXWriter.serialize(model)
        return FileWrapper(regularFileWithContents: data)
    }
}

/// Dedicated GPX export document used for "Export GPX Copy…" (and converting FIT files to editable GPX).
struct GPXExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.gpx] }
    static var writableContentTypes: [UTType] { [.gpx] }

    var data: Data

    init(model: TrackDocumentModel) {
        self.data = GPXWriter.serialize(model)
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension TrackFileDocument {
    static var previewSample: TrackFileDocument {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let points: [TrackPoint] = (0..<60).map { i in
            let t = Double(i) / 59.0
            let lat = 37.8199 + t * 0.025 + sin(t * .pi * 2) * 0.004
            let lon = -122.4783 - t * 0.032
            let ele = 65.0 + sin(t * .pi) * 240.0 + cos(t * .pi * 4) * 18.0
            return TrackPoint(
                coordinate: TrackCoordinate(latitude: lat, longitude: lon),
                elevation: ele,
                timestamp: baseDate.addingTimeInterval(Double(i) * 45),
                speed: 4.5 + sin(t * .pi * 2) * 1.4,
                heartRate: 138 + Int(sin(t * .pi) * 28),
                cadence: 82 + Int(cos(t * .pi * 3) * 6),
                power: 215 + Int(sin(t * .pi) * 75),
                temperature: 17.5 - sin(t * .pi) * 2.0
            )
        }
        var tracks = [Track(name: "Marin Headlands Loop", type: "Cycling", colorIndex: 0, segments: [TrackSegment(points: points)])]
        var routes: [Route] = []
        TrackAnalytics.populateDerivedMetrics(tracks: &tracks, routes: &routes)

        let waypoints = [
            Waypoint(coordinate: TrackCoordinate(latitude: 37.832, longitude: -122.495), elevation: 280, name: "Hawk Hill Summit", symbol: "Summit", type: "Summit")
        ]

        let model = TrackDocumentModel(
            format: .gpx,
            fileName: "MarinHeadlands.gpx",
            metadata: TrackMetadata(name: "Marin Headlands Loop", creator: "Track Editor Preview", sport: "Cycling"),
            tracks: tracks,
            routes: routes,
            waypoints: waypoints
        )
        return TrackFileDocument(model: model)
    }
}
