//
//  TrackCoreTests.swift
//  TrackCoreTests
//

import CoreGraphics
import Foundation
import Testing
@testable import TrackCore

struct TrackCoreTests {
    // MARK: - GPX Parsing Tests

    @Test func parsesGPXTracksRoutesWaypointsAndTelemetryLosslessly() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="UnitTestGenerator" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" xmlns:custom="http://example.com/custom">
          <metadata>
            <name>Alpine Ridge</name>
            <desc>Morning ridge hike</desc>
            <author><name>Ada</name></author>
            <time>2026-06-15T08:00:00Z</time>
            <custom:tag foo="bar">preserved-meta</custom:tag>
          </metadata>
          <wpt lat="46.5197" lon="6.6323" customAttr="keep">
            <ele>495.5</ele>
            <name>Trailhead</name>
            <sym>Parking</sym>
            <custom:note>Free parking</custom:note>
          </wpt>
          <rte>
            <name>Shortcut Route</name>
            <rtept lat="46.5200" lon="6.6330"><ele>500</ele></rtept>
            <rtept lat="46.5250" lon="6.6400"><ele>560</ele></rtept>
          </rte>
          <trk>
            <name>Main Ascent</name>
            <type>Hiking</type>
            <trkseg>
              <trkpt lat="46.5197" lon="6.6323">
                <ele>500.0</ele>
                <time>2026-06-15T08:00:00Z</time>
                <extensions>
                  <gpxtpx:TrackPointExtension>
                    <gpxtpx:hr>132</gpxtpx:hr>
                    <gpxtpx:cad>78</gpxtpx:cad>
                    <gpxtpx:atemp>14.5</gpxtpx:atemp>
                  </gpxtpx:TrackPointExtension>
                  <power>210</power>
                </extensions>
              </trkpt>
              <trkpt lat="46.5220" lon="6.6350">
                <ele>545.0</ele>
                <time>2026-06-15T08:05:00.500Z</time>
                <extensions>
                  <gpxtpx:TrackPointExtension>
                    <gpxtpx:hr>148</gpxtpx:hr>
                    <gpxtpx:cad>84</gpxtpx:cad>
                    <gpxtpx:atemp>13.0</gpxtpx:atemp>
                  </gpxtpx:TrackPointExtension>
                  <power>250</power>
                </extensions>
              </trkpt>
            </trkseg>
          </trk>
          <custom:rootExtra>hello</custom:rootExtra>
        </gpx>
        """

        let model = try TrackParser.parse(data: Data(gpx.utf8), fileName: "alpine.gpx")

        #expect(model.format == .gpx)
        #expect(model.warnings.isEmpty)
        #expect(model.metadata.name == "Alpine Ridge")
        #expect(model.metadata.author == "Ada")
        #expect(model.metadata.creator == "UnitTestGenerator")
        #expect(model.metadata.rawXMLChildren.count == 1)
        #expect(model.metadata.rawXMLChildren.first?.name == "custom:tag")

        #expect(model.waypoints.count == 1)
        #expect(model.waypoints[0].name == "Trailhead")
        #expect(model.waypoints[0].extraAttributes["customAttr"] == "keep")
        #expect(model.waypoints[0].rawXMLChildren.first?.name == "custom:note")

        #expect(model.routes.count == 1)
        #expect(model.routes[0].points.count == 2)

        #expect(model.tracks.count == 1)
        let pts = model.tracks[0].allPoints
        #expect(pts.count == 2)
        #expect(pts[0].heartRate == 132)
        #expect(pts[0].cadence == 78)
        #expect(pts[0].power == 210)
        #expect(pts[0].temperature == 14.5)
        #expect(pts[1].heartRate == 148)
        #expect(pts[1].rawXMLChildren.first?.name == "extensions")

        // Lossless root preservation
        #expect(model.gpxPreservation?.version == "1.1")
        #expect(model.gpxPreservation?.unrecognizedRootChildren.first?.name == "custom:rootExtra")

        // Derived stats
        let stats = TrackAnalytics.statistics(for: model)
        #expect(stats.source == .computedFromPoints)
        #expect((stats.totalDistance ?? 0) > 250)
        #expect((stats.elevationGain ?? 0) >= 44.0)
        #expect((stats.elapsedDuration ?? 0) > 300.0)
    }

    @Test func recoversDataFromTruncatedGPXWithWarning() throws {
        let truncated = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <trk><name>Cut Short</name><trkseg>
            <trkpt lat="37.7749" lon="-122.4194"><ele>12</ele></trkpt>
            <trkpt lat="37.7760" lon="-122.4180"><ele>25</ele></trkpt>
            <trkpt lat="37.77
        """
        let model = try TrackParser.parse(data: Data(truncated.utf8), fileName: "cut.gpx")
        #expect(model.tracks.count == 1)
        #expect(model.tracks[0].allPoints.count == 2)
        #expect(!model.warnings.isEmpty)
    }

    // MARK: - Garmin FIT Binary Parsing Tests

    @Test func parsesFITActivitySessionLapAndRecords() throws {
        var builder = SyntheticFITBuilder()
        let startFITTime: UInt32 = 1_100_000_000

        // file_id (mesg 0): type=4 (activity), manufacturer=1 (Garmin)
        builder.defineMessage(local: 0, global: 0, fields: [
            (0, 1, 0x00), // type enum
            (1, 2, 0x84), // manufacturer uint16
            (4, 4, 0x86)  // time_created uint32
        ])
        builder.writeDataMessage(local: 0) { w in
            w.u8(4)
            w.u16(1)
            w.u32(startFITTime)
        }

        // record (mesg 20)
        builder.defineMessage(local: 1, global: 20, fields: [
            (253, 4, 0x86), // timestamp
            (0, 4, 0x85),   // position_lat sint32
            (1, 4, 0x85),   // position_long sint32
            (5, 4, 0x86),   // distance uint32 (/100)
            (78, 4, 0x86),  // enhanced_altitude uint32 (/5 - 500)
            (73, 4, 0x86),  // enhanced_speed uint32 (/1000)
            (3, 1, 0x02),   // heart_rate uint8
            (4, 1, 0x02),   // cadence uint8
            (7, 2, 0x84),   // power uint16
            (13, 1, 0x01)   // temperature sint8
        ])

        let coords: [(Double, Double, Double, Double)] = [
            (37.7749, -122.4194, 0.0, 100.0),
            (37.7760, -122.4180, 180.0, 125.0),
            (37.7780, -122.4160, 460.0, 160.0)
        ]
        for (idx, item) in coords.enumerated() {
            builder.writeDataMessage(local: 1) { w in
                w.u32(startFITTime + UInt32(idx * 30))
                w.s32(Self.degreesToSemicircles(item.0))
                w.s32(Self.degreesToSemicircles(item.1))
                w.u32(UInt32(item.2 * 100))
                w.u32(UInt32((item.3 + 500.0) * 5.0))
                w.u32(5_500) // 5.5 m/s
                w.u8(UInt8(140 + idx * 5))
                w.u8(88)
                w.u16(240)
                w.s8(19)
            }
        }

        // lap (mesg 19)
        builder.defineMessage(local: 2, global: 19, fields: [
            (253, 4, 0x86), // timestamp
            (2, 4, 0x86),   // start_time
            (7, 4, 0x86),   // total_elapsed_time (/1000)
            (8, 4, 0x86),   // total_timer_time (/1000)
            (9, 4, 0x86),   // total_distance (/100)
            (15, 1, 0x02),  // avg_hr
            (21, 2, 0x84)   // total_ascent
        ])
        builder.writeDataMessage(local: 2) { w in
            w.u32(startFITTime + 60)
            w.u32(startFITTime)
            w.u32(60_000)
            w.u32(58_000)
            w.u32(50_000) // 500m device-reported lap
            w.u8(145)
            w.u16(62)
        }

        // session (mesg 18)
        builder.defineMessage(local: 3, global: 18, fields: [
            (253, 4, 0x86),
            (5, 1, 0x00),   // sport = 2 (Cycling)
            (7, 4, 0x86),   // total_elapsed_time
            (8, 4, 0x86),   // total_timer_time
            (9, 4, 0x86),   // total_distance = 510m (intentionally distinct from point sum to verify device preference)
            (16, 1, 0x02),  // avg_hr
            (22, 2, 0x84)   // total_ascent = 65m
        ])
        builder.writeDataMessage(local: 3) { w in
            w.u32(startFITTime + 60)
            w.u8(2)
            w.u32(60_000)
            w.u32(58_000)
            w.u32(51_000)
            w.u8(146)
            w.u16(65)
        }

        let fitData = builder.build()
        let model = try TrackParser.parse(data: fitData, fileName: "ride.fit")

        #expect(model.format == .fit)
        #expect(model.warnings.isEmpty)
        #expect(model.metadata.manufacturer == "Garmin")
        #expect(model.metadata.sport == "Cycling")
        #expect(model.tracks.count == 1)
        #expect(model.tracks[0].allPoints.count == 3)
        #expect(model.laps.count == 1)
        #expect(model.sessions.count == 1)
        #expect(model.fitPreservation?.messages.count == 6)

        let p0 = model.tracks[0].allPoints[0]
        #expect(abs((p0.coordinate?.latitude ?? 0) - 37.7749) < 0.0001)
        #expect(abs((p0.elevation ?? 0) - 100.0) < 0.25)
        #expect(p0.heartRate == 140)
        #expect(p0.power == 240)
        #expect(p0.temperature == 19.0)

        // Unfiltered stats prefer device-reported session summary
        let unfilteredStats = TrackAnalytics.statistics(for: model)
        #expect(unfilteredStats.source == .deviceSession)
        #expect(unfilteredStats.totalDistance == 510.0)
        #expect(unfilteredStats.elevationGain == 65.0)

        // Filtered stats recompute from points
        let emptyTrackFilter = TrackAnalytics.statistics(for: model, visibleTrackIDs: [])
        #expect(emptyTrackFilter.source == .computedFromPoints)
        #expect(emptyTrackFilter.pointCount == 0)
    }

    @Test func parsesFITCompressedTimestampsAndRollover() throws {
        var builder = SyntheticFITBuilder()
        // Base timestamp whose lower 5 bits = 28 (0x1C)
        let baseTS: UInt32 = (1_100_000_000 & ~UInt32(0x1F)) | 28

        builder.defineMessage(local: 0, global: 20, fields: [
            (253, 4, 0x86),
            (3, 1, 0x02)
        ])
        builder.writeDataMessage(local: 0) { w in
            w.u32(baseTS)
            w.u8(130)
        }

        // Define local 1 without explicit timestamp field — uses compressed timestamp header
        builder.defineMessage(local: 1, global: 20, fields: [
            (3, 1, 0x02)
        ])
        // Offset = 30 -> +2 seconds from baseTS
        builder.writeCompressedTimestampMessage(local: 1, timeOffset: 30) { w in
            w.u8(135)
        }
        // Offset = 4 -> rolls over 5-bit boundary (+6 seconds from offset 30 -> +8 seconds from baseTS)
        builder.writeCompressedTimestampMessage(local: 1, timeOffset: 4) { w in
            w.u8(142)
        }

        let model = try TrackParser.parse(data: builder.build())
        #expect(model.warnings.isEmpty)
        let pts = model.allTrackPoints
        #expect(pts.count == 3)
        let t0 = try #require(pts[0].timestamp)
        let t1 = try #require(pts[1].timestamp)
        let t2 = try #require(pts[2].timestamp)
        #expect(Int(t1.timeIntervalSince(t0).rounded()) == 2)
        #expect(Int(t2.timeIntervalSince(t0).rounded()) == 8)
    }

    @Test func parsesFITBigEndianDeveloperFieldsAndChainedFiles() throws {
        // File 1: Big-endian record + developer data field ("Stryd Power")
        var file1 = SyntheticFITBuilder()
        file1.defineMessage(local: 0, global: 207, fields: [
            (3, 1, 0x02) // developer_data_index
        ])
        file1.writeDataMessage(local: 0) { w in w.u8(0) }

        file1.defineMessage(local: 1, global: 206, fields: [
            (0, 1, 0x02),  // developer_data_index
            (1, 1, 0x02),  // field_definition_number
            (2, 1, 0x02),  // fit_base_type_id = uint16 (0x84)
            (3, 12, 0x07)  // field_name string
        ])
        file1.writeDataMessage(local: 1) { w in
            w.u8(0)
            w.u8(1)
            w.u8(0x84)
            w.fixedString("Stryd Power", length: 12)
        }

        // Big-endian record definition with 1 developer field
        file1.defineMessage(
            local: 2,
            global: 20,
            bigEndian: true,
            fields: [
                (0, 4, 0x85), // lat
                (1, 4, 0x85)  // lon
            ],
            developerFields: [
                (1, 2, 0)     // fieldNumber=1, size=2, devIndex=0
            ]
        )
        file1.writeDataMessage(local: 2, bigEndian: true) { w in
            w.s32(Self.degreesToSemicircles(51.5074))
            w.s32(Self.degreesToSemicircles(-0.1278))
            w.u16(315) // developer power
        }

        // File 2 (chained): Course + Course Point + Location
        var file2 = SyntheticFITBuilder()
        file2.defineMessage(local: 0, global: 31, fields: [
            (5, 16, 0x07) // course name
        ])
        file2.writeDataMessage(local: 0) { w in
            w.fixedString("Thames Loop", length: 16)
        }
        file2.defineMessage(local: 1, global: 32, fields: [
            (2, 4, 0x85), // lat
            (3, 4, 0x85), // lon
            (5, 1, 0x00), // type = 1 (Summit)
            (6, 12, 0x07) // name
        ])
        file2.writeDataMessage(local: 1) { w in
            w.s32(Self.degreesToSemicircles(51.5100))
            w.s32(Self.degreesToSemicircles(-0.1200))
            w.u8(1)
            w.fixedString("Lookout", length: 12)
        }
        file2.defineMessage(local: 2, global: 29, fields: [
            (0, 12, 0x07), // location name
            (1, 4, 0x85),  // lat
            (2, 4, 0x85)   // lon
        ])
        file2.writeDataMessage(local: 2) { w in
            w.fixedString("Cafe Stop", length: 12)
            w.s32(Self.degreesToSemicircles(51.5120))
            w.s32(Self.degreesToSemicircles(-0.1180))
        }

        var combined = file1.build()
        combined.append(file2.build())

        let model = try TrackParser.parse(data: combined, fileName: "chained.fit")
        #expect(model.warnings.isEmpty)
        #expect(model.fitPreservation?.chainedFileCount == 2)
        #expect(model.fitPreservation?.fieldDescriptions.count == 1)
        #expect(model.tracks.count == 1)
        #expect(model.tracks[0].allPoints[0].power == 315)
        #expect(abs((model.tracks[0].allPoints[0].coordinate?.latitude ?? 0) - 51.5074) < 0.0001)
        #expect(model.waypoints.count == 2)
        #expect(model.waypoints[0].name == "Lookout")
        #expect(model.waypoints[1].name == "Cafe Stop")
    }

    @Test func handlesFITIndoorWorkoutBadCRCAndTruncation() throws {
        var builder = SyntheticFITBuilder()
        let baseTS: UInt32 = 1_100_000_000
        builder.defineMessage(local: 0, global: 20, fields: [
            (253, 4, 0x86),
            (3, 1, 0x02),
            (7, 2, 0x84)
        ])
        for i in 0..<5 {
            builder.writeDataMessage(local: 0) { w in
                w.u32(baseTS + UInt32(i * 10))
                w.u8(UInt8(140 + i))
                w.u16(UInt16(200 + i * 15))
            }
        }

        // Corrupt trailing CRC byte
        var badCRCData = builder.build()
        badCRCData[badCRCData.count - 1] ^= 0xFF
        let badCRCModel = try TrackParser.parse(data: badCRCData, fileName: "indoor.fit")
        #expect(!badCRCModel.hasGPSData)
        #expect(badCRCModel.allTrackPoints.count == 5)
        #expect(!badCRCModel.warnings.isEmpty)
        #expect(TrackAnalytics.availableMetrics(in: badCRCModel.allTrackPoints).contains(.power))
        #expect(TrackAnalytics.availableMetrics(in: badCRCModel.allTrackPoints).contains(.heartRate))

        // Truncate mid-last-record
        let truncatedData = badCRCData.prefix(badCRCData.count - 5)
        let truncatedModel = try TrackParser.parse(data: Data(truncatedData), fileName: "truncated.fit")
        #expect(truncatedModel.allTrackPoints.count == 4)
        #expect(!truncatedModel.warnings.isEmpty)
    }

    // MARK: - Analytics & Offline Rendering Tests

    @Test func simplifiesPolylinesAndRendersOfflineThumbnails() throws {
        let coords = (0..<500).map { i in
            TrackCoordinate(
                latitude: 37.7 + Double(i) * 0.0005,
                longitude: -122.4 + sin(Double(i) * 0.1) * 0.002
            )
        }
        let simplified = TrackAnalytics.simplifyPolyline(coords, maxPoints: 100)
        #expect(simplified.count <= 100)
        #expect(simplified.first == coords.first)
        #expect(simplified.last == coords.last)

        let points = coords.enumerated().map { idx, c in
            TrackPoint(coordinate: c, elevation: 100 + Double(idx) * 0.5, power: 200 + idx % 50)
        }
        let model = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Render Test", segments: [TrackSegment(points: points)])]
        )

        // Render GPS thumbnail into an offscreen CGContext
        let width = 256
        let height = 256
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        OfflineRouteRenderer.draw(document: model, in: context, size: CGSize(width: width, height: height))
        let image = context.makeImage()
        #expect(image != nil)
        #expect(image?.width == width)
    }

    // MARK: - Helpers

    private static func degreesToSemicircles(_ degrees: Double) -> Int32 {
        Int32((degrees / FITParser.semicircleToDegrees).rounded())
    }
}

// MARK: - Synthetic FIT Binary Encoder for Unit Tests

private struct SyntheticFITBuilder {
    private var payload = Data()

    mutating func defineMessage(
        local: UInt8,
        global: UInt16,
        bigEndian: Bool = false,
        fields: [(UInt8, UInt8, UInt8)],
        developerFields: [(UInt8, UInt8, UInt8)] = []
    ) {
        let devFlag: UInt8 = developerFields.isEmpty ? 0x00 : 0x20
        payload.append(0x40 | devFlag | (local & 0x0F))
        payload.append(0x00) // reserved
        payload.append(bigEndian ? 1 : 0)
        if bigEndian {
            payload.append(UInt8((global >> 8) & 0xFF))
            payload.append(UInt8(global & 0xFF))
        } else {
            payload.append(UInt8(global & 0xFF))
            payload.append(UInt8((global >> 8) & 0xFF))
        }
        payload.append(UInt8(fields.count))
        for f in fields {
            payload.append(f.0)
            payload.append(f.1)
            payload.append(f.2)
        }
        if !developerFields.isEmpty {
            payload.append(UInt8(developerFields.count))
            for df in developerFields {
                payload.append(df.0)
                payload.append(df.1)
                payload.append(df.2)
            }
        }
    }

    mutating func writeDataMessage(local: UInt8, bigEndian: Bool = false, _ write: (inout FITWriter) -> Void) {
        payload.append(local & 0x0F)
        var writer = FITWriter(bigEndian: bigEndian)
        write(&writer)
        payload.append(writer.data)
    }

    mutating func writeCompressedTimestampMessage(local: UInt8, timeOffset: UInt8, bigEndian: Bool = false, _ write: (inout FITWriter) -> Void) {
        let header: UInt8 = 0x80 | ((local & 0x03) << 5) | (timeOffset & 0x1F)
        payload.append(header)
        var writer = FITWriter(bigEndian: bigEndian)
        write(&writer)
        payload.append(writer.data)
    }

    func build() -> Data {
        var header = Data()
        header.append(14)   // header size
        header.append(0x20) // protocol 2.0
        header.append(0xE0) // profile 2144 LE
        header.append(0x08)
        let size = UInt32(payload.count)
        header.append(UInt8(size & 0xFF))
        header.append(UInt8((size >> 8) & 0xFF))
        header.append(UInt8((size >> 16) & 0xFF))
        header.append(UInt8((size >> 24) & 0xFF))
        header.append(contentsOf: [0x2E, 0x46, 0x49, 0x54]) // ".FIT"
        let headerCRC = FITParser.crc16(header)
        header.append(UInt8(headerCRC & 0xFF))
        header.append(UInt8((headerCRC >> 8) & 0xFF))

        var file = Data()
        file.append(header)
        file.append(payload)
        let fileCRC = FITParser.crc16(file)
        file.append(UInt8(fileCRC & 0xFF))
        file.append(UInt8((fileCRC >> 8) & 0xFF))
        return file
    }
}

private struct FITWriter {
    var data = Data()
    let bigEndian: Bool

    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func s8(_ v: Int8) { data.append(UInt8(bitPattern: v)) }

    mutating func u16(_ v: UInt16) {
        if bigEndian {
            data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8(v & 0xFF))
        } else {
            data.append(UInt8(v & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
        }
    }

    mutating func u32(_ v: UInt32) {
        if bigEndian {
            data.append(UInt8((v >> 24) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8(v & 0xFF))
        } else {
            data.append(UInt8(v & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF))
            data.append(UInt8((v >> 24) & 0xFF))
        }
    }

    mutating func s32(_ v: Int32) {
        u32(UInt32(bitPattern: v))
    }

    mutating func fixedString(_ text: String, length: Int) {
        let bytes = Array(text.utf8.prefix(length))
        data.append(contentsOf: bytes)
        if bytes.count < length {
            data.append(contentsOf: [UInt8](repeating: 0, count: length - bytes.count))
        }
    }
}
