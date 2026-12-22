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

    // MARK: - GPX Writing & Editing Engine Tests

    @Test func roundTripsGPXLosslesslyAndSynthesizesFITExtensions() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="UnitTestGenerator" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" xmlns:custom="http://example.com/custom">
          <metadata>
            <name>Alpine &amp; Ridge</name>
            <desc>Morning ridge hike</desc>
            <author><name>Ada</name></author>
            <time>2026-06-15T08:00:00Z</time>
            <custom:tag foo="bar">preserved-meta</custom:tag>
          </metadata>
          <wpt lat="46.519700" lon="6.632300" customAttr="keep">
            <ele>495.5</ele>
            <name>Trailhead</name>
            <sym>Parking</sym>
            <custom:note>Free parking</custom:note>
          </wpt>
          <rte>
            <name>Shortcut Route</name>
            <rtept lat="46.520000" lon="6.633000"><ele>500</ele></rtept>
            <rtept lat="46.525000" lon="6.640000"><ele>560</ele></rtept>
          </rte>
          <trk>
            <name>Main Ascent</name>
            <type>Hiking</type>
            <trkseg>
              <trkpt lat="46.519700" lon="6.632300">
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
              <trkpt lat="46.522000" lon="6.635000">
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

        let original = try TrackParser.parse(data: Data(gpx.utf8), fileName: "alpine.gpx")
        let writtenData = GPXWriter.serialize(original)
        let reparsed = try TrackParser.parse(data: writtenData, fileName: "alpine-roundtrip.gpx")

        #expect(reparsed.warnings.isEmpty)
        #expect(reparsed.metadata.name == "Alpine & Ridge")
        #expect(reparsed.metadata.author == "Ada")
        #expect(reparsed.metadata.creator == "UnitTestGenerator")
        #expect(reparsed.metadata.rawXMLChildren.first?.name == "custom:tag")
        #expect(reparsed.metadata.rawXMLChildren.first?.attributes["foo"] == "bar")
        #expect(reparsed.waypoints.count == 1)
        #expect(reparsed.waypoints[0].extraAttributes["customAttr"] == "keep")
        #expect(reparsed.waypoints[0].rawXMLChildren.first?.name == "custom:note")
        #expect(reparsed.routes.count == 1)
        #expect(reparsed.routes[0].points.count == 2)
        #expect(reparsed.tracks.count == 1)
        #expect(reparsed.tracks[0].allPoints.count == 2)
        #expect(reparsed.tracks[0].allPoints[0].heartRate == 132)
        #expect(reparsed.tracks[0].allPoints[0].cadence == 78)
        #expect(reparsed.tracks[0].allPoints[0].power == 210)
        #expect(reparsed.tracks[0].allPoints[0].temperature == 14.5)
        #expect(reparsed.gpxPreservation?.unrecognizedRootChildren.first?.name == "custom:rootExtra")

        // Synthesize gpxtpx extensions when serializing a FIT-origin model without rawXMLChildren
        let fitOrigin = TrackDocumentModel(
            format: .fit,
            metadata: TrackMetadata(name: "FIT Ride", sport: "Cycling"),
            tracks: [
                Track(
                    name: "FIT Track",
                    segments: [
                        TrackSegment(points: [
                            TrackPoint(
                                coordinate: TrackCoordinate(latitude: 37.7749, longitude: -122.4194),
                                elevation: 42.5,
                                timestamp: Date(timeIntervalSince1970: 1_750_000_000),
                                heartRate: 151,
                                cadence: 92,
                                power: 275,
                                temperature: 18.5
                            )
                        ])
                    ]
                )
            ]
        )
        let exportedGPX = GPXWriter.serialize(fitOrigin)
        let reparsedFIT = try TrackParser.parse(data: exportedGPX, fileName: "ride.gpx")
        #expect(reparsedFIT.warnings.isEmpty)
        #expect(reparsedFIT.tracks[0].allPoints.count == 1)
        let pt = reparsedFIT.tracks[0].allPoints[0]
        #expect(pt.heartRate == 151)
        #expect(pt.cadence == 92)
        #expect(pt.power == 275)
        #expect(pt.temperature == 18.5)
    }

    @Test func deletesSinglePointAndRecomputesDerivedMetrics() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let seg1 = TrackSegment(points: [
            TrackPoint(coordinate: TrackCoordinate(latitude: 37.7700, longitude: -122.4200), elevation: 10, timestamp: baseDate),
            TrackPoint(coordinate: TrackCoordinate(latitude: 37.7850, longitude: -122.4000), elevation: 99, timestamp: baseDate.addingTimeInterval(5)), // wayward spike
            TrackPoint(coordinate: TrackCoordinate(latitude: 37.7704, longitude: -122.4200), elevation: 12, timestamp: baseDate.addingTimeInterval(10))
        ])
        let seg2 = TrackSegment(points: [
            TrackPoint(coordinate: TrackCoordinate(latitude: 37.7710, longitude: -122.4200), elevation: 15, timestamp: baseDate.addingTimeInterval(20))
        ])

        var model = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Spike Ride", segments: [seg1, seg2])]
        )
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)
        let target = EditableSeriesTarget.track(model.tracks[0].id)

        let beforeDistance = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(beforeDistance > 4000) // inflated by spike

        // Delete the spike at flatIndex 1
        let deleted = TrackEditorEngine.deletePoint(in: &model, target: target, at: 1)
        #expect(deleted)
        #expect(model.tracks[0].allPoints.count == 3)

        let afterDistance = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(afterDistance < 200)

        // Delete the sole point of segment 2 (flatIndex 2) -> empty segment is pruned
        let deletedSeg2 = TrackEditorEngine.deletePoint(in: &model, target: target, at: 2)
        #expect(deletedSeg2)
        #expect(model.tracks[0].segments.count == 1)
        #expect(model.tracks[0].allPoints.count == 2)
    }

    @Test func trimsTrackWithKeepRangeAndCutsMiddleWithBridgeOrSplit() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let points = (0..<10).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(latitude: 37.7700 + Double(i) * 0.0002, longitude: -122.4200),
                elevation: 100.0 + Double(i),
                timestamp: baseDate.addingTimeInterval(Double(i * 10))
            )
        }

        // Test keepRange across two segments
        var multiSegModel = TrackDocumentModel(
            format: .gpx,
            tracks: [
                Track(
                    name: "Two Segs",
                    segments: [
                        TrackSegment(points: Array(points[0..<5])),
                        TrackSegment(points: Array(points[5..<10]))
                    ]
                )
            ]
        )
        let multiTarget = EditableSeriesTarget.track(multiSegModel.tracks[0].id)
        let entries = TrackEditorEngine.points(in: multiSegModel, target: multiTarget)
        #expect(TrackEditorEngine.segmentBreakIndices(in: entries) == [5])

        // Verify single-point rangeSummary does not crash and reports 0m
        let singleSummary = TrackEditorEngine.rangeSummary(entries: entries, range: 3...3)
        #expect(singleSummary.pointCount == 1)
        #expect(singleSummary.distanceMeters == 0)

        let kept = TrackEditorEngine.keepRange(in: &multiSegModel, target: multiTarget, range: 2...7)
        #expect(kept)
        #expect(multiSegModel.tracks[0].segments.count == 2)
        #expect(multiSegModel.tracks[0].segments[0].points.count == 3) // indices 2,3,4
        #expect(multiSegModel.tracks[0].segments[1].points.count == 3) // indices 5,6,7

        // Test cutRange with .bridgeGap (keeps 1 continuous segment)
        var bridgeModel = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Single", segments: [TrackSegment(points: points)])]
        )
        let bridgeTarget = EditableSeriesTarget.track(bridgeModel.tracks[0].id)
        #expect(TrackEditorEngine.cutRange(in: &bridgeModel, target: bridgeTarget, range: 3...6, mode: .bridgeGap))
        #expect(bridgeModel.tracks[0].segments.count == 1)
        #expect(bridgeModel.tracks[0].allPoints.count == 6)

        // Test cutRange with .splitSegment (splits into 2 <trkseg>s)
        var splitModel = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Single", segments: [TrackSegment(points: points)])]
        )
        let splitTarget = EditableSeriesTarget.track(splitModel.tracks[0].id)
        #expect(TrackEditorEngine.cutRange(in: &splitModel, target: splitTarget, range: 3...6, mode: .splitSegment))
        #expect(splitModel.tracks[0].segments.count == 2)
        #expect(splitModel.tracks[0].segments[0].points.count == 3) // 0,1,2
        #expect(splitModel.tracks[0].segments[1].points.count == 3) // 7,8,9
    }

    @Test func detectsGPSDetourEndpointAndSpeedSpikesWithoutFalsePositives() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        // 1. Normal smooth curved trail -> 0 spikes
        let smoothPoints = (0..<25).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(
                    latitude: 37.7700 + Double(i) * 0.0001,
                    longitude: -122.4200 + sin(Double(i) * 0.3) * 0.00005
                ),
                timestamp: baseDate.addingTimeInterval(Double(i * 5))
            )
        }
        let smoothModel = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Smooth", segments: [TrackSegment(points: smoothPoints)])]
        )
        let smoothEntries = TrackEditorEngine.points(in: smoothModel, target: .track(smoothModel.tracks[0].id))
        #expect(TrackEditorEngine.detectSpikes(in: smoothEntries).isEmpty)

        // 2. Interior single-point GPS detour + start glitch + intentional segment break
        var seg1Points = smoothPoints
        seg1Points[0] = TrackPoint(
            coordinate: TrackCoordinate(latitude: 37.7750, longitude: -122.4300), // ~1 km start glitch
            timestamp: baseDate
        )
        seg1Points[12] = TrackPoint(
            coordinate: TrackCoordinate(latitude: 37.7760, longitude: -122.4100), // ~1 km interior detour spike
            timestamp: baseDate.addingTimeInterval(12 * 5)
        )
        // Segment 2 starts 5 km away (intentional <trkseg> break -> should NOT be flagged)
        let seg2Points = (0..<10).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(
                    latitude: 37.8200 + Double(i) * 0.0001,
                    longitude: -122.4200
                ),
                timestamp: baseDate.addingTimeInterval(Double(300 + i * 5))
            )
        }

        let spikyModel = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Spiky", segments: [TrackSegment(points: seg1Points), TrackSegment(points: seg2Points)])]
        )
        let spikyEntries = TrackEditorEngine.points(in: spikyModel, target: .track(spikyModel.tracks[0].id))
        let spikes = TrackEditorEngine.detectSpikes(in: spikyEntries)
        let flaggedIndices = Set(spikes.map(\.flatIndex))

        #expect(flaggedIndices.contains(0))   // start glitch flagged
        #expect(flaggedIndices.contains(12))  // interior detour spike flagged
        #expect(!flaggedIndices.contains(13)) // innocent return point NOT flagged
        #expect(!flaggedIndices.contains(25)) // start of segment 2 NOT flagged as spike
        #expect(spikes.count == 2)
    }

    @Test func movesPointPreservingTelemetryAndClearingSpike() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let customNode = TrackCore.XMLNode(name: "extensions", text: "keep-me")
        let spikeID = UUID()

        var points: [TrackPoint] = (0..<10).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(latitude: 37.7700 + Double(i) * 0.0001, longitude: -122.4200),
                elevation: 100.0 + Double(i),
                timestamp: baseDate.addingTimeInterval(Double(i * 5)),
                heartRate: 140 + i
            )
        }
        // Turn point 5 into a 1 km wayward spike with custom XML extensions
        points[5] = TrackPoint(
            id: spikeID,
            coordinate: TrackCoordinate(latitude: 37.7795, longitude: -122.4100),
            elevation: 105.0,
            timestamp: baseDate.addingTimeInterval(25),
            heartRate: 145,
            rawXMLChildren: [customNode]
        )

        var model = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Draggable Track", segments: [TrackSegment(points: points)])],
            routes: [
                Route(
                    name: "Draggable Route",
                    points: [
                        TrackPoint(coordinate: TrackCoordinate(latitude: 37.7700, longitude: -122.4200)),
                        TrackPoint(coordinate: TrackCoordinate(latitude: 37.7710, longitude: -122.4200))
                    ]
                )
            ]
        )
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)

        let trackTarget = EditableSeriesTarget.track(model.tracks[0].id)
        let spikesBefore = TrackEditorEngine.detectSpikes(in: TrackEditorEngine.points(in: model, target: trackTarget))
        #expect(spikesBefore.map(\.flatIndex) == [5])
        let distanceBefore = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(distanceBefore > 2000)

        // Drag point 5 back onto the trail
        let correctedCoord = TrackCoordinate(latitude: 37.7705, longitude: -122.4200)
        let moved = TrackEditorEngine.movePoint(in: &model, target: trackTarget, at: 5, to: correctedCoord)
        #expect(moved)

        let movedPoint = model.tracks[0].allPoints[5]
        #expect(movedPoint.id == spikeID)
        #expect(movedPoint.coordinate == correctedCoord)
        #expect(movedPoint.elevation == 105.0)
        #expect(movedPoint.heartRate == 145)
        #expect(movedPoint.rawXMLChildren == [customNode])

        // Spike clears and total distance shrinks back to normal
        let spikesAfter = TrackEditorEngine.detectSpikes(in: TrackEditorEngine.points(in: model, target: trackTarget))
        #expect(spikesAfter.isEmpty)
        let distanceAfter = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(distanceAfter < 250)

        // Also verify moving a route point
        let routeTarget = EditableSeriesTarget.route(model.routes[0].id)
        let newRouteCoord = TrackCoordinate(latitude: 37.7715, longitude: -122.4190)
        #expect(TrackEditorEngine.movePoint(in: &model, target: routeTarget, at: 1, to: newRouteCoord))
        #expect(model.routes[0].points[1].coordinate == newRouteCoord)
    }

    @Test func editsMetricValuesAndPersistsAcrossGPXRoundTrip() throws {
        // Verify display <-> raw SI conversions for both metric and imperial units
        let sampleRawByMetric: [(TelemetryMetric, Double)] = [
            (.elevation, 512.5),
            (.speed, 6.25),
            (.heartRate, 156.0),
            (.cadence, 88.0),
            (.power, 265.0),
            (.temperature, 19.5)
        ]
        for (metric, raw) in sampleRawByMetric {
            for unitPref in [UnitPreference.metric, UnitPreference.imperial] {
                let display = metric.displayValue(from: raw, units: unitPref)
                let roundTripped = metric.rawValue(fromDisplayValue: display, units: unitPref)
                #expect(abs(roundTripped - raw) < 0.001)
            }
        }
        // Negative values clamp to 0 for non-negative metrics, while elevation/temperature allow negatives
        #expect(TelemetryMetric.speed.rawValue(fromDisplayValue: -5, units: .metric) == 0)
        #expect(TelemetryMetric.heartRate.rawValue(fromDisplayValue: -10, units: .metric) == 0)
        #expect(TelemetryMetric.elevation.rawValue(fromDisplayValue: -20, units: .metric) == -20)
        #expect(TelemetryMetric.temperature.rawValue(fromDisplayValue: -5, units: .metric) == -5)

        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="UnitTest" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
          <trk>
            <name>Metric Edit Ride</name>
            <trkseg>
              <trkpt lat="46.520000" lon="6.630000">
                <ele>500.0</ele>
                <time>2026-06-15T08:00:00Z</time>
                <extensions>
                  <gpxtpx:TrackPointExtension>
                    <gpxtpx:hr>130</gpxtpx:hr>
                    <gpxtpx:cad>80</gpxtpx:cad>
                    <gpxtpx:atemp>15.0</gpxtpx:atemp>
                  </gpxtpx:TrackPointExtension>
                  <power>200</power>
                </extensions>
              </trkpt>
              <trkpt lat="46.521000" lon="6.631000">
                <ele>510.0</ele>
                <time>2026-06-15T08:00:30Z</time>
                <extensions>
                  <gpxtpx:TrackPointExtension>
                    <gpxtpx:hr>140</gpxtpx:hr>
                    <gpxtpx:cad>85</gpxtpx:cad>
                    <gpxtpx:atemp>15.5</gpxtpx:atemp>
                  </gpxtpx:TrackPointExtension>
                  <power>220</power>
                </extensions>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        var model = try TrackParser.parse(data: Data(gpx.utf8), fileName: "metric-edit.gpx")
        let target = EditableSeriesTarget.track(model.tracks[0].id)

        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .elevation, rawValue: 575.25))
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .speed, rawValue: 8.5))
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .heartRate, rawValue: 168))
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .cadence, rawValue: 94))
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .power, rawValue: 315))
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: target, at: 1, metric: .temperature, rawValue: 21.4))

        // Recomputing derived metrics should preserve explicitly edited speed
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)
        #expect(abs((model.tracks[0].allPoints[1].speed ?? 0) - 8.5) < 0.001)

        // Round-trip through GPX serialization and re-parsing
        let written = GPXWriter.serialize(model)
        let reparsed = try TrackParser.parse(data: written, fileName: "metric-edit-saved.gpx")
        #expect(reparsed.warnings.isEmpty)

        let pt = reparsed.tracks[0].allPoints[1]
        #expect(abs((pt.elevation ?? 0) - 575.25) < 0.01)
        #expect(abs((pt.speed ?? 0) - 8.5) < 0.01)
        #expect(pt.heartRate == 168)
        #expect(pt.cadence == 94)
        #expect(pt.power == 315)
        #expect(abs((pt.temperature ?? 0) - 21.4) < 0.05)
    }

    @Test func mergesAdjacentAndAllTrackSegments() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        func makePoint(_ idx: Int, lat: Double) -> TrackPoint {
            TrackPoint(
                coordinate: TrackCoordinate(latitude: lat, longitude: -122.4200),
                elevation: 100.0 + Double(idx),
                timestamp: baseDate.addingTimeInterval(Double(idx * 20))
            )
        }

        let seg0 = TrackSegment(points: [makePoint(0, lat: 37.7700), makePoint(1, lat: 37.7710)])
        let seg1 = TrackSegment(points: [makePoint(2, lat: 37.7730), makePoint(3, lat: 37.7740)])
        let seg2 = TrackSegment(points: [makePoint(4, lat: 37.7760), makePoint(5, lat: 37.7770)])

        var model = TrackDocumentModel(
            format: .gpx,
            tracks: [Track(name: "Split Hike", segments: [seg0, seg1, seg2])]
        )
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)

        let target = EditableSeriesTarget.track(model.tracks[0].id)
        let initialDistance = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(TrackEditorEngine.segmentBreakIndices(in: TrackEditorEngine.points(in: model, target: target)) == [2, 4])

        // Merge segment 2 into segment 1 (0-indexed: secondSegmentIndex == 2)
        #expect(TrackEditorEngine.mergeAdjacentSegments(in: &model, target: target, secondSegmentIndex: 2))
        #expect(model.tracks[0].segments.count == 2)
        #expect(model.tracks[0].segments[0].points.count == 2)
        #expect(model.tracks[0].segments[1].points.count == 4)
        #expect(TrackEditorEngine.segmentBreakIndices(in: TrackEditorEngine.points(in: model, target: target)) == [2])

        let afterOneMergeDistance = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(afterOneMergeDistance > initialDistance + 150)

        // Merge remaining segments into a single continuous track segment
        #expect(TrackEditorEngine.mergeAllSegments(in: &model, target: target))
        #expect(model.tracks[0].segments.count == 1)
        #expect(model.tracks[0].segments[0].points.count == 6)
        #expect(TrackEditorEngine.segmentBreakIndices(in: TrackEditorEngine.points(in: model, target: target)).isEmpty)

        let afterAllMergeDistance = TrackAnalytics.statistics(for: model).totalDistance ?? 0
        #expect(afterAllMergeDistance > afterOneMergeDistance + 150)

        // Ensure GPX export preserves the merged single segment
        let written = GPXWriter.serialize(model)
        let reparsed = try TrackParser.parse(data: written, fileName: "merged.gpx")
        #expect(reparsed.warnings.isEmpty)
        #expect(reparsed.tracks[0].segments.count == 1)
        #expect(reparsed.tracks[0].allPoints.count == 6)
    }

    @Test func cyclesAvailableTelemetryMetricsForwardAndBackward() {
        let metrics: [TelemetryMetric] = [.elevation, .speed, .heartRate, .power]

        #expect(TelemetryMetric.cycled(from: .elevation, in: metrics, by: 1) == .speed)
        #expect(TelemetryMetric.cycled(from: .power, in: metrics, by: 1) == .elevation)
        #expect(TelemetryMetric.cycled(from: .elevation, in: metrics, by: -1) == .power)
        #expect(TelemetryMetric.cycled(from: .speed, in: metrics, by: -1) == .elevation)
        #expect(TelemetryMetric.cycled(from: .temperature, in: metrics, by: 1) == .speed)
        #expect(TelemetryMetric.cycled(from: .elevation, in: [.elevation], by: 1) == .elevation)
        #expect(TelemetryMetric.cycled(from: .elevation, in: [], by: 1) == nil)
    }

    @Test func editsSequentiallyAcrossMultipleTracksAndSegments() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        func makePt(_ idx: Int, lat: Double, lon: Double = -122.4200, ele: Double = 100.0) -> TrackPoint {
            TrackPoint(
                coordinate: TrackCoordinate(latitude: lat, longitude: lon),
                elevation: ele + Double(idx),
                timestamp: baseDate.addingTimeInterval(Double(idx * 15))
            )
        }

        // Track 1 has 2 segments (2 pts + 2 pts); Track 2 is 2 km away with 1 segment (3 pts)
        let track1 = Track(
            name: "Morning Leg",
            segments: [
                TrackSegment(points: [makePt(0, lat: 37.7700), makePt(1, lat: 37.7705)]),
                TrackSegment(points: [makePt(2, lat: 37.7720), makePt(3, lat: 37.7725)])
            ]
        )
        let track2 = Track(
            name: "Afternoon Leg",
            segments: [
                TrackSegment(points: [
                    makePt(4, lat: 37.7900),
                    makePt(5, lat: 37.7905),
                    makePt(6, lat: 37.7910)
                ])
            ]
        )

        var model = TrackDocumentModel(format: .gpx, tracks: [track1, track2])
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)

        // Multi-track files default to `.allTracks` as the first editable target
        let targets = TrackEditorEngine.editableTargets(in: model)
        #expect(targets.first == .allTracks)
        #expect(targets.count == 3) // .allTracks + track1 + track2

        let entries = TrackEditorEngine.points(in: model, target: .allTracks)
        #expect(entries.count == 7)
        #expect(entries.map(\.trackIndex) == [0, 0, 0, 0, 1, 1, 1])
        #expect(entries.map(\.segmentIndex) == [0, 0, 1, 1, 2, 2, 2])
        #expect(entries.map(\.localSegmentIndex) == [0, 0, 1, 1, 0, 0, 0])
        #expect(TrackEditorEngine.segmentBreakIndices(in: entries) == [2, 4])
        #expect(TrackEditorEngine.trackBreakIndices(in: entries) == [4])

        // Transitions between tracks/segments must not be falsely flagged as GPS spikes
        #expect(TrackEditorEngine.detectSpikes(in: entries).isEmpty)

        // Move & edit a metric on a point in Track 2 via flat index
        let movedCoord = TrackCoordinate(latitude: 37.7906, longitude: -122.4195)
        #expect(TrackEditorEngine.movePoint(in: &model, target: .allTracks, at: 5, to: movedCoord))
        #expect(model.tracks[1].segments[0].points[1].coordinate == movedCoord)
        #expect(TrackEditorEngine.setMetricValue(in: &model, target: .allTracks, at: 5, metric: .elevation, rawValue: 245.5))
        #expect(model.tracks[1].segments[0].points[1].elevation == 245.5)

        // Delete a point in Track 2 via flat index
        #expect(TrackEditorEngine.deletePoint(in: &model, target: .allTracks, at: 6))
        #expect(TrackEditorEngine.points(in: model, target: .allTracks).count == 6)

        // Merge across the track boundary (secondSegmentIndex == 2 joins Track 1 Seg 2 & Track 2 Seg 1)
        #expect(TrackEditorEngine.mergeAdjacentSegments(in: &model, target: .allTracks, secondSegmentIndex: 2))
        #expect(model.tracks.count == 1)
        #expect(model.tracks[0].segments.count == 2)
        #expect(model.tracks[0].segments[1].points.count == 4)

        // Now test cutting across a track boundary in `.bridgeGap` vs `.splitSegment`
        var splitModel = TrackDocumentModel(format: .gpx, tracks: [track1, track2])
        #expect(TrackEditorEngine.cutRange(in: &splitModel, target: .allTracks, range: 3...4, mode: .splitSegment))
        #expect(splitModel.tracks.count == 2)
        #expect(TrackEditorEngine.points(in: splitModel, target: .allTracks).count == 5)

        var bridgedModel = TrackDocumentModel(format: .gpx, tracks: [track1, track2])
        #expect(TrackEditorEngine.cutRange(in: &bridgedModel, target: .allTracks, range: 3...4, mode: .bridgeGap))
        #expect(bridgedModel.tracks.count == 1)
        #expect(bridgedModel.tracks[0].segments.count == 2)
        #expect(TrackEditorEngine.points(in: bridgedModel, target: .allTracks).count == 5)

        // Test keepRange spanning across both tracks and mergeAllSegments across both tracks
        var keptModel = TrackDocumentModel(format: .gpx, tracks: [track1, track2])
        #expect(TrackEditorEngine.keepRange(in: &keptModel, target: .allTracks, range: 1...5))
        #expect(keptModel.tracks.count == 2)
        #expect(TrackEditorEngine.points(in: keptModel, target: .allTracks).count == 5)

        #expect(TrackEditorEngine.mergeAllSegments(in: &keptModel, target: .allTracks))
        #expect(keptModel.tracks.count == 1)
        #expect(keptModel.tracks[0].segments.count == 1)
        #expect(keptModel.tracks[0].allPoints.count == 5)

        let reparsed = try TrackParser.parse(data: GPXWriter.serialize(keptModel), fileName: "merged-tracks.gpx")
        #expect(reparsed.warnings.isEmpty)
        #expect(reparsed.tracks.count == 1)
        #expect(reparsed.tracks[0].allPoints.count == 5)
    }

    @Test func splitsDocumentInclusivelyAtPointWithMetadataAndGPXRoundTrip() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let points: [TrackPoint] = (0..<6).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(latitude: 37.7700 + Double(i) * 0.001, longitude: -122.4200),
                elevation: 100.0 + Double(i) * 10.0,
                timestamp: baseDate.addingTimeInterval(Double(i * 30)),
                heartRate: 130 + i * 3
            )
        }
        let waypoint = Waypoint(
            coordinate: TrackCoordinate(latitude: 37.7720, longitude: -122.4200),
            elevation: 120.0,
            name: "Midpoint Cafe"
        )
        var model = TrackDocumentModel(
            format: .gpx,
            fileName: "CoastalRide.gpx",
            metadata: TrackMetadata(name: "Coastal Ride"),
            tracks: [Track(name: "Main", segments: [TrackSegment(points: points)])],
            waypoints: [waypoint]
        )
        TrackEditorEngine.recomputeDerivedMetrics(in: &model)

        let target = EditableSeriesTarget.track(model.tracks[0].id)

        // Splitting at the very first or last point must return nil
        #expect(TrackEditorEngine.splitDocument(model, target: target, at: 0) == nil)
        #expect(TrackEditorEngine.splitDocument(model, target: target, at: 5) == nil)

        // Split inclusively at point index 2: Part 1 has 0...2 (3 pts), Part 2 has 2...5 (4 pts)
        let split = try #require(TrackEditorEngine.splitDocument(model, target: target, at: 2))

        let firstPoints = split.first.allTrackPoints
        let secondPoints = split.second.allTrackPoints
        #expect(firstPoints.count == 3)
        #expect(secondPoints.count == 4)

        // Part 1 ends with point #2, Part 2 starts with an exact copy (different UUID) of point #2
        #expect(firstPoints.last?.coordinate == points[2].coordinate)
        #expect(firstPoints.last?.elevation == points[2].elevation)
        #expect(firstPoints.last?.timestamp == points[2].timestamp)
        #expect(secondPoints.first?.coordinate == points[2].coordinate)
        #expect(secondPoints.first?.elevation == points[2].elevation)
        #expect(secondPoints.first?.timestamp == points[2].timestamp)
        #expect(firstPoints.last?.id != secondPoints.first?.id)

        // Derived distances start cleanly at 0 for both halves
        #expect((firstPoints.first?.distance ?? -1) == 0)
        #expect((secondPoints.first?.distance ?? -1) == 0)
        #expect((secondPoints.last?.distance ?? 0) > 250)

        // Metadata & filenames updated cleanly
        #expect(split.first.fileName == "CoastalRide - Part 1.gpx")
        #expect(split.second.fileName == "CoastalRide - Part 2.gpx")
        #expect(split.first.metadata.name == "Coastal Ride (Part 1)")
        #expect(split.second.metadata.name == "Coastal Ride (Part 2)")

        // Both halves serialize & re-parse losslessly as GPX
        let reparsed1 = try TrackParser.parse(data: GPXWriter.serialize(split.first), fileName: "part1.gpx")
        let reparsed2 = try TrackParser.parse(data: GPXWriter.serialize(split.second), fileName: "part2.gpx")
        #expect(reparsed1.warnings.isEmpty)
        #expect(reparsed2.warnings.isEmpty)
        #expect(reparsed1.allTrackPoints.count == 3)
        #expect(reparsed2.allTrackPoints.count == 4)
        #expect(reparsed1.allTrackPoints.last?.coordinate == reparsed2.allTrackPoints.first?.coordinate)
    }

    @Test func combinesDocumentsAcrossJoinModesAndDeduplicatesSplitSeam() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let originalPoints: [TrackPoint] = (0..<6).map { i in
            TrackPoint(
                coordinate: TrackCoordinate(latitude: 46.5200 + Double(i) * 0.001, longitude: 6.6300),
                elevation: 500.0 + Double(i) * 15.0,
                timestamp: baseDate.addingTimeInterval(Double(i * 40))
            )
        }
        let sharedWaypoint = Waypoint(
            coordinate: TrackCoordinate(latitude: 46.5220, longitude: 6.6300),
            elevation: 530.0,
            name: "Summit"
        )
        var original = TrackDocumentModel(
            format: .gpx,
            fileName: "Alpine.gpx",
            metadata: TrackMetadata(name: "Alpine Loop"),
            tracks: [Track(name: "Alpine", segments: [TrackSegment(points: originalPoints)])],
            waypoints: [sharedWaypoint]
        )
        TrackEditorEngine.recomputeDerivedMetrics(in: &original)

        let target = EditableSeriesTarget.track(original.tracks[0].id)
        let split = try #require(TrackEditorEngine.splitDocument(original, target: target, at: 3))

        #expect(TrackEditorEngine.earliestTimestamp(in: split.first) == originalPoints[0].timestamp)
        #expect(TrackEditorEngine.earliestTimestamp(in: split.second) == originalPoints[3].timestamp)

        // 1. Separate Tracks mode
        let separate = try #require(
            TrackEditorEngine.combineDocuments([split.first, split.second], mode: .separateTracks, name: "Recombined")
        )
        #expect(separate.tracks.count == 2)
        #expect(separate.tracks[0].colorIndex == 0)
        #expect(separate.tracks[1].colorIndex == 1)
        #expect(separate.waypoints.count == 1) // deduplicated shared waypoint
        #expect(separate.metadata.name == "Recombined")

        // 2. Single Track with Separate Segments mode
        let segmented = try #require(
            TrackEditorEngine.combineDocuments([split.first, split.second], mode: .singleTrackSeparateSegments)
        )
        #expect(segmented.tracks.count == 1)
        #expect(segmented.tracks[0].segments.count == 2)

        // 3. Single Continuous Segment mode deduplicates the exact shared split seam point
        let continuous = try #require(
            TrackEditorEngine.combineDocuments([split.first, split.second], mode: .singleContinuousSegment)
        )
        #expect(continuous.tracks.count == 1)
        #expect(continuous.tracks[0].segments.count == 1)
        #expect(continuous.allTrackPoints.count == originalPoints.count)

        let reparsed = try TrackParser.parse(data: GPXWriter.serialize(continuous), fileName: "combined.gpx")
        #expect(reparsed.warnings.isEmpty)
        #expect(reparsed.allTrackPoints.count == originalPoints.count)
    }

    @Test func insertsDocumentsAtStartOrEndPreservingHostMetadata() throws {
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        func makeDoc(fileName: String, title: String, trackName: String, startLat: Double, timeOffset: TimeInterval) -> TrackDocumentModel {
            let pts = (0..<3).map { i in
                TrackPoint(
                    coordinate: TrackCoordinate(latitude: startLat + Double(i) * 0.001, longitude: -122.42),
                    elevation: 100.0 + Double(i) * 5.0,
                    timestamp: baseDate.addingTimeInterval(timeOffset + Double(i * 20))
                )
            }
            return TrackDocumentModel(
                format: .gpx,
                fileName: fileName,
                metadata: TrackMetadata(name: title, author: "Test Author"),
                tracks: [Track(name: trackName, segments: [TrackSegment(points: pts)])]
            )
        }

        let current = makeDoc(fileName: "MainRide.gpx", title: "Main Ride", trackName: "Main", startLat: 37.770, timeOffset: 600)
        let warmup = makeDoc(fileName: "Warmup.gpx", title: "Warmup", trackName: "Warmup", startLat: 37.760, timeOffset: 0)
        let cooldown = makeDoc(fileName: "Cooldown.gpx", title: "Cooldown", trackName: "Cooldown", startLat: 37.780, timeOffset: 1200)

        // Insert at start: Warmup precedes Main, while preserving MainRide's filename & metadata
        let withWarmup = try #require(
            TrackEditorEngine.insertDocuments([warmup], into: current, at: .start)
        )
        #expect(withWarmup.fileName == "MainRide.gpx")
        #expect(withWarmup.metadata.name == "Main Ride")
        #expect(withWarmup.metadata.author == "Test Author")
        #expect(withWarmup.tracks.map(\.name) == ["Warmup", "Main"])
        #expect(withWarmup.allTrackPoints.count == 6)

        // Insert at end: Cooldown follows Main
        let withCooldown = try #require(
            TrackEditorEngine.insertDocuments([cooldown], into: withWarmup, at: .end)
        )
        #expect(withCooldown.fileName == "MainRide.gpx")
        #expect(withCooldown.metadata.name == "Main Ride")
        #expect(withCooldown.tracks.map(\.name) == ["Warmup", "Main", "Cooldown"])
        #expect(withCooldown.allTrackPoints.count == 9)

        let reparsed = try TrackParser.parse(data: GPXWriter.serialize(withCooldown), fileName: "inserted.gpx")
        #expect(reparsed.warnings.isEmpty)
        #expect(reparsed.tracks.count == 3)
        #expect(reparsed.allTrackPoints.count == 9)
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
