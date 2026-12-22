//
//  TrackDocumentModel.swift
//  TrackCore
//

import CoreLocation
import Foundation

// MARK: - Top-Level Document Model

public enum TrackFileFormat: String, Sendable, Equatable, Codable {
    case gpx
    case fit

    public var displayName: String {
        switch self {
        case .gpx: return "GPX"
        case .fit: return "Garmin FIT"
        }
    }
}

public enum ParseWarningSeverity: String, Sendable, Equatable {
    case info
    case warning
}

public struct ParseWarning: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let severity: ParseWarningSeverity
    public let message: String
    public let detail: String?

    public init(
        id: UUID = UUID(),
        severity: ParseWarningSeverity = .warning,
        message: String,
        detail: String? = nil
    ) {
        self.id = id
        self.severity = severity
        self.message = message
        self.detail = detail
    }
}

public struct TrackDocumentModel: Sendable, Equatable {
    public var format: TrackFileFormat
    public var fileName: String?
    public var metadata: TrackMetadata
    public var tracks: [Track]
    public var routes: [Route]
    public var waypoints: [Waypoint]
    public var laps: [LapSummary]
    public var sessions: [SessionSummary]
    public var warnings: [ParseWarning]

    /// Lossless raw preservation for future round-trip editing.
    public var gpxPreservation: GPXRawPreservation?
    public var fitPreservation: FITRawPreservation?

    public init(
        format: TrackFileFormat,
        fileName: String? = nil,
        metadata: TrackMetadata = TrackMetadata(),
        tracks: [Track] = [],
        routes: [Route] = [],
        waypoints: [Waypoint] = [],
        laps: [LapSummary] = [],
        sessions: [SessionSummary] = [],
        warnings: [ParseWarning] = [],
        gpxPreservation: GPXRawPreservation? = nil,
        fitPreservation: FITRawPreservation? = nil
    ) {
        self.format = format
        self.fileName = fileName
        self.metadata = metadata
        self.tracks = tracks
        self.routes = routes
        self.waypoints = waypoints
        self.laps = laps
        self.sessions = sessions
        self.warnings = warnings
        self.gpxPreservation = gpxPreservation
        self.fitPreservation = fitPreservation
    }

    /// Display title prioritizing document metadata, first track/route name, or filename.
    public var displayTitle: String {
        if let name = metadata.name, !name.isEmpty { return name }
        if let trackName = tracks.first?.name, !trackName.isEmpty { return trackName }
        if let routeName = routes.first?.name, !routeName.isEmpty { return routeName }
        if let fileName, !fileName.isEmpty {
            return URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        }
        return "Untitled Track"
    }

    /// Returns true if any track, route, or waypoint contains a valid GPS coordinate.
    public var hasGPSData: Bool {
        if !waypoints.isEmpty { return true }
        for track in tracks {
            for segment in track.segments {
                if segment.points.contains(where: { $0.coordinate != nil }) {
                    return true
                }
            }
        }
        for route in routes {
            if route.points.contains(where: { $0.coordinate != nil }) {
                return true
            }
        }
        return false
    }

    /// All track points across all tracks and segments, in order.
    public var allTrackPoints: [TrackPoint] {
        tracks.flatMap { $0.segments.flatMap(\.points) }
    }
}

// MARK: - Metadata

public struct TrackMetadata: Sendable, Equatable {
    public var name: String?
    public var description: String?
    public var author: String?
    public var copyright: String?
    public var time: Date?
    public var keywords: String?
    public var creator: String?
    public var sport: String?
    public var subSport: String?
    public var manufacturer: String?
    public var product: String?
    public var rawXMLChildren: [XMLNode]

    public init(
        name: String? = nil,
        description: String? = nil,
        author: String? = nil,
        copyright: String? = nil,
        time: Date? = nil,
        keywords: String? = nil,
        creator: String? = nil,
        sport: String? = nil,
        subSport: String? = nil,
        manufacturer: String? = nil,
        product: String? = nil,
        rawXMLChildren: [XMLNode] = []
    ) {
        self.name = name
        self.description = description
        self.author = author
        self.copyright = copyright
        self.time = time
        self.keywords = keywords
        self.creator = creator
        self.sport = sport
        self.subSport = subSport
        self.manufacturer = manufacturer
        self.product = product
        self.rawXMLChildren = rawXMLChildren
    }
}

// MARK: - Geometry & Points

public struct TrackCoordinate: Sendable, Hashable, Equatable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite &&
        latitude >= -90.0 && latitude <= 90.0 &&
        longitude >= -180.0 && longitude <= 180.0
    }

    public var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public struct TrackPoint: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var coordinate: TrackCoordinate?
    public var elevation: Double?       // meters
    public var timestamp: Date?
    public var distance: Double?        // cumulative meters (from file or computed)
    public var speed: Double?           // m/s
    public var heartRate: Int?          // bpm
    public var cadence: Int?            // rpm / spm
    public var power: Int?              // watts
    public var temperature: Double?     // Celsius
    public var course: Double?          // degrees
    public var name: String?
    public var comment: String?
    public var description: String?
    public var symbol: String?
    public var rawXMLChildren: [XMLNode]
    public var extraAttributes: [String: String]

    public init(
        id: UUID = UUID(),
        coordinate: TrackCoordinate? = nil,
        elevation: Double? = nil,
        timestamp: Date? = nil,
        distance: Double? = nil,
        speed: Double? = nil,
        heartRate: Int? = nil,
        cadence: Int? = nil,
        power: Int? = nil,
        temperature: Double? = nil,
        course: Double? = nil,
        name: String? = nil,
        comment: String? = nil,
        description: String? = nil,
        symbol: String? = nil,
        rawXMLChildren: [XMLNode] = [],
        extraAttributes: [String: String] = [:]
    ) {
        self.id = id
        self.coordinate = coordinate
        self.elevation = elevation
        self.timestamp = timestamp
        self.distance = distance
        self.speed = speed
        self.heartRate = heartRate
        self.cadence = cadence
        self.power = power
        self.temperature = temperature
        self.course = course
        self.name = name
        self.comment = comment
        self.description = description
        self.symbol = symbol
        self.rawXMLChildren = rawXMLChildren
        self.extraAttributes = extraAttributes
    }
}

public struct TrackSegment: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var points: [TrackPoint]
    public var rawXMLChildren: [XMLNode]

    public init(
        id: UUID = UUID(),
        points: [TrackPoint] = [],
        rawXMLChildren: [XMLNode] = []
    ) {
        self.id = id
        self.points = points
        self.rawXMLChildren = rawXMLChildren
    }

    public var coordinates: [TrackCoordinate] {
        points.compactMap(\.coordinate)
    }
}

public struct Track: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String?
    public var comment: String?
    public var description: String?
    public var type: String?
    public var number: Int?
    public var colorIndex: Int
    public var segments: [TrackSegment]
    public var rawXMLChildren: [XMLNode]

    public init(
        id: UUID = UUID(),
        name: String? = nil,
        comment: String? = nil,
        description: String? = nil,
        type: String? = nil,
        number: Int? = nil,
        colorIndex: Int = 0,
        segments: [TrackSegment] = [],
        rawXMLChildren: [XMLNode] = []
    ) {
        self.id = id
        self.name = name
        self.comment = comment
        self.description = description
        self.type = type
        self.number = number
        self.colorIndex = colorIndex
        self.segments = segments
        self.rawXMLChildren = rawXMLChildren
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        if let number { return "Track \(number)" }
        return "Track \(colorIndex + 1)"
    }

    public var allPoints: [TrackPoint] {
        segments.flatMap(\.points)
    }

    public var allCoordinates: [TrackCoordinate] {
        segments.flatMap(\.coordinates)
    }
}

public struct Route: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String?
    public var comment: String?
    public var description: String?
    public var type: String?
    public var number: Int?
    public var colorIndex: Int
    public var points: [TrackPoint]
    public var rawXMLChildren: [XMLNode]

    public init(
        id: UUID = UUID(),
        name: String? = nil,
        comment: String? = nil,
        description: String? = nil,
        type: String? = nil,
        number: Int? = nil,
        colorIndex: Int = 0,
        points: [TrackPoint] = [],
        rawXMLChildren: [XMLNode] = []
    ) {
        self.id = id
        self.name = name
        self.comment = comment
        self.description = description
        self.type = type
        self.number = number
        self.colorIndex = colorIndex
        self.points = points
        self.rawXMLChildren = rawXMLChildren
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        if let number { return "Route \(number)" }
        return "Route \(colorIndex + 1)"
    }

    public var coordinates: [TrackCoordinate] {
        points.compactMap(\.coordinate)
    }
}

public struct Waypoint: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var coordinate: TrackCoordinate
    public var elevation: Double?
    public var timestamp: Date?
    public var name: String?
    public var comment: String?
    public var description: String?
    public var symbol: String?
    public var type: String?
    public var distance: Double?
    public var rawXMLChildren: [XMLNode]
    public var extraAttributes: [String: String]

    public init(
        id: UUID = UUID(),
        coordinate: TrackCoordinate,
        elevation: Double? = nil,
        timestamp: Date? = nil,
        name: String? = nil,
        comment: String? = nil,
        description: String? = nil,
        symbol: String? = nil,
        type: String? = nil,
        distance: Double? = nil,
        rawXMLChildren: [XMLNode] = [],
        extraAttributes: [String: String] = [:]
    ) {
        self.id = id
        self.coordinate = coordinate
        self.elevation = elevation
        self.timestamp = timestamp
        self.name = name
        self.comment = comment
        self.description = description
        self.symbol = symbol
        self.type = type
        self.distance = distance
        self.rawXMLChildren = rawXMLChildren
        self.extraAttributes = extraAttributes
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        if let type, !type.isEmpty { return type }
        return "Waypoint"
    }
}

// MARK: - FIT Summaries (Laps & Sessions)

public struct LapSummary: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var index: Int
    public var startTime: Date?
    public var timestamp: Date?
    public var totalElapsedTime: Double?    // seconds
    public var totalTimerTime: Double?      // seconds
    public var totalDistance: Double?       // meters
    public var totalAscent: Double?         // meters
    public var totalDescent: Double?        // meters
    public var averageSpeed: Double?        // m/s
    public var maxSpeed: Double?            // m/s
    public var averageHeartRate: Int?       // bpm
    public var maxHeartRate: Int?           // bpm
    public var averageCadence: Int?         // rpm
    public var averagePower: Int?           // watts
    public var maxPower: Int?               // watts
    public var totalCalories: Int?          // kcal
    public var startCoordinate: TrackCoordinate?
    public var endCoordinate: TrackCoordinate?

    public init(
        id: UUID = UUID(),
        index: Int,
        startTime: Date? = nil,
        timestamp: Date? = nil,
        totalElapsedTime: Double? = nil,
        totalTimerTime: Double? = nil,
        totalDistance: Double? = nil,
        totalAscent: Double? = nil,
        totalDescent: Double? = nil,
        averageSpeed: Double? = nil,
        maxSpeed: Double? = nil,
        averageHeartRate: Int? = nil,
        maxHeartRate: Int? = nil,
        averageCadence: Int? = nil,
        averagePower: Int? = nil,
        maxPower: Int? = nil,
        totalCalories: Int? = nil,
        startCoordinate: TrackCoordinate? = nil,
        endCoordinate: TrackCoordinate? = nil
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.timestamp = timestamp
        self.totalElapsedTime = totalElapsedTime
        self.totalTimerTime = totalTimerTime
        self.totalDistance = totalDistance
        self.totalAscent = totalAscent
        self.totalDescent = totalDescent
        self.averageSpeed = averageSpeed
        self.maxSpeed = maxSpeed
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.averageCadence = averageCadence
        self.averagePower = averagePower
        self.maxPower = maxPower
        self.totalCalories = totalCalories
        self.startCoordinate = startCoordinate
        self.endCoordinate = endCoordinate
    }

    public var displayName: String {
        "Lap \(index + 1)"
    }
}

public struct SessionSummary: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var sport: String?
    public var subSport: String?
    public var startTime: Date?
    public var timestamp: Date?
    public var totalElapsedTime: Double?
    public var totalTimerTime: Double?
    public var totalDistance: Double?
    public var totalAscent: Double?
    public var totalDescent: Double?
    public var averageSpeed: Double?
    public var maxSpeed: Double?
    public var averageHeartRate: Int?
    public var maxHeartRate: Int?
    public var averageCadence: Int?
    public var averagePower: Int?
    public var maxPower: Int?
    public var totalCalories: Int?
    public var minAltitude: Double?
    public var maxAltitude: Double?

    public init(
        id: UUID = UUID(),
        sport: String? = nil,
        subSport: String? = nil,
        startTime: Date? = nil,
        timestamp: Date? = nil,
        totalElapsedTime: Double? = nil,
        totalTimerTime: Double? = nil,
        totalDistance: Double? = nil,
        totalAscent: Double? = nil,
        totalDescent: Double? = nil,
        averageSpeed: Double? = nil,
        maxSpeed: Double? = nil,
        averageHeartRate: Int? = nil,
        maxHeartRate: Int? = nil,
        averageCadence: Int? = nil,
        averagePower: Int? = nil,
        maxPower: Int? = nil,
        totalCalories: Int? = nil,
        minAltitude: Double? = nil,
        maxAltitude: Double? = nil
    ) {
        self.id = id
        self.sport = sport
        self.subSport = subSport
        self.startTime = startTime
        self.timestamp = timestamp
        self.totalElapsedTime = totalElapsedTime
        self.totalTimerTime = totalTimerTime
        self.totalDistance = totalDistance
        self.totalAscent = totalAscent
        self.totalDescent = totalDescent
        self.averageSpeed = averageSpeed
        self.maxSpeed = maxSpeed
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.averageCadence = averageCadence
        self.averagePower = averagePower
        self.maxPower = maxPower
        self.totalCalories = totalCalories
        self.minAltitude = minAltitude
        self.maxAltitude = maxAltitude
    }
}

// MARK: - Lossless Preservation (Future Round-Trip Editing)

public struct XMLNode: Sendable, Equatable {
    public var name: String
    public var attributes: [String: String]
    public var text: String?
    public var children: [XMLNode]

    public init(
        name: String,
        attributes: [String: String] = [:],
        text: String? = nil,
        children: [XMLNode] = []
    ) {
        self.name = name
        self.attributes = attributes
        self.text = text
        self.children = children
    }
}

public struct GPXRawPreservation: Sendable, Equatable {
    public var version: String?
    public var creator: String?
    public var rootAttributes: [String: String]
    public var unrecognizedRootChildren: [XMLNode]

    public init(
        version: String? = nil,
        creator: String? = nil,
        rootAttributes: [String: String] = [:],
        unrecognizedRootChildren: [XMLNode] = []
    ) {
        self.version = version
        self.creator = creator
        self.rootAttributes = rootAttributes
        self.unrecognizedRootChildren = unrecognizedRootChildren
    }
}

public struct FITDeveloperDataID: Sendable, Equatable {
    public var developerDataIndex: UInt8
    public var applicationID: Data?
    public var manufacturerID: UInt16?
    public var applicationVersion: UInt32?

    public init(
        developerDataIndex: UInt8,
        applicationID: Data? = nil,
        manufacturerID: UInt16? = nil,
        applicationVersion: UInt32? = nil
    ) {
        self.developerDataIndex = developerDataIndex
        self.applicationID = applicationID
        self.manufacturerID = manufacturerID
        self.applicationVersion = applicationVersion
    }
}

public struct FITFieldDescription: Sendable, Equatable {
    public var developerDataIndex: UInt8
    public var fieldDefinitionNumber: UInt8
    public var fitBaseTypeID: UInt8
    public var fieldName: String?
    public var units: String?
    public var scale: Double?
    public var offset: Double?
    public var nativeMessageNumber: UInt16?
    public var nativeFieldNumber: UInt8?

    public init(
        developerDataIndex: UInt8,
        fieldDefinitionNumber: UInt8,
        fitBaseTypeID: UInt8,
        fieldName: String? = nil,
        units: String? = nil,
        scale: Double? = nil,
        offset: Double? = nil,
        nativeMessageNumber: UInt16? = nil,
        nativeFieldNumber: UInt8? = nil
    ) {
        self.developerDataIndex = developerDataIndex
        self.fieldDefinitionNumber = fieldDefinitionNumber
        self.fitBaseTypeID = fitBaseTypeID
        self.fieldName = fieldName
        self.units = units
        self.scale = scale
        self.offset = offset
        self.nativeMessageNumber = nativeMessageNumber
        self.nativeFieldNumber = nativeFieldNumber
    }
}

public struct FITRawField: Sendable, Equatable {
    public var fieldDefinitionNumber: UInt8
    public var baseType: UInt8
    public var rawBytes: Data

    public init(fieldDefinitionNumber: UInt8, baseType: UInt8, rawBytes: Data) {
        self.fieldDefinitionNumber = fieldDefinitionNumber
        self.baseType = baseType
        self.rawBytes = rawBytes
    }
}

public struct FITRawDeveloperField: Sendable, Equatable {
    public var developerDataIndex: UInt8
    public var fieldNumber: UInt8
    public var rawBytes: Data

    public init(developerDataIndex: UInt8, fieldNumber: UInt8, rawBytes: Data) {
        self.developerDataIndex = developerDataIndex
        self.fieldNumber = fieldNumber
        self.rawBytes = rawBytes
    }
}

public struct FITRawMessage: Sendable, Equatable {
    public var fileIndex: Int
    public var globalMessageNumber: UInt16
    public var localMessageType: UInt8
    public var isBigEndian: Bool
    public var isCompressedTimestamp: Bool
    public var fields: [FITRawField]
    public var developerFields: [FITRawDeveloperField]

    public init(
        fileIndex: Int,
        globalMessageNumber: UInt16,
        localMessageType: UInt8,
        isBigEndian: Bool,
        isCompressedTimestamp: Bool,
        fields: [FITRawField],
        developerFields: [FITRawDeveloperField]
    ) {
        self.fileIndex = fileIndex
        self.globalMessageNumber = globalMessageNumber
        self.localMessageType = localMessageType
        self.isBigEndian = isBigEndian
        self.isCompressedTimestamp = isCompressedTimestamp
        self.fields = fields
        self.developerFields = developerFields
    }
}

public struct FITRawPreservation: Sendable, Equatable {
    public var protocolVersion: UInt8
    public var profileVersion: UInt16
    public var chainedFileCount: Int
    public var developerDataIDs: [FITDeveloperDataID]
    public var fieldDescriptions: [FITFieldDescription]
    public var messages: [FITRawMessage]

    public init(
        protocolVersion: UInt8 = 0,
        profileVersion: UInt16 = 0,
        chainedFileCount: Int = 1,
        developerDataIDs: [FITDeveloperDataID] = [],
        fieldDescriptions: [FITFieldDescription] = [],
        messages: [FITRawMessage] = []
    ) {
        self.protocolVersion = protocolVersion
        self.profileVersion = profileVersion
        self.chainedFileCount = chainedFileCount
        self.developerDataIDs = developerDataIDs
        self.fieldDescriptions = fieldDescriptions
        self.messages = messages
    }
}
