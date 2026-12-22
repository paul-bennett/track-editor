//
//  GPXParser.swift
//  TrackCore
//

import Foundation

public enum GPXParser {
    public static func parse(data: Data, fileName: String? = nil) throws -> TrackDocumentModel {
        guard !data.isEmpty else {
            throw TrackParseError.emptyFile
        }

        let delegate = GPXParserDelegate(fileName: fileName)
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = delegate
        xmlParser.shouldProcessNamespaces = false
        xmlParser.shouldReportNamespacePrefixes = false
        xmlParser.shouldResolveExternalEntities = false

        let succeeded = xmlParser.parse()
        let model = delegate.finalizeModel(parseSucceeded: succeeded, parserError: xmlParser.parserError, line: xmlParser.lineNumber, column: xmlParser.columnNumber)

        if !succeeded && !delegate.sawGPXRoot && model.tracks.isEmpty && model.routes.isEmpty && model.waypoints.isEmpty {
            let reason = xmlParser.parserError?.localizedDescription ?? "Malformed XML"
            throw TrackParseError.invalidGPX(reason)
        }

        return model
    }
}

// MARK: - XMLParserDelegate Implementation

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    private enum Context {
        case root
        case gpx
        case metadata
        case metadataAuthor
        case metadataCopyright
        case waypoint
        case route
        case routePoint
        case track
        case trackSegment
        case trackPoint
        case rawNode
    }

    private struct RawNodeBuilder {
        var name: String
        var attributes: [String: String]
        var text: String = ""
        var children: [XMLNode] = []

        func build() -> XMLNode {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return XMLNode(
                name: name,
                attributes: attributes,
                text: trimmed.isEmpty ? nil : trimmed,
                children: children
            )
        }
    }

    private let fileName: String?
    private(set) var sawGPXRoot = false

    private var contextStack: [Context] = [.root]
    private var elementNameStack: [String] = []
    private var textBuffer: String = ""

    // Built document pieces
    private var metadata = TrackMetadata()
    private var preservation = GPXRawPreservation()
    private var tracks: [Track] = []
    private var routes: [Route] = []
    private var waypoints: [Waypoint] = []
    private var warnings: [ParseWarning] = []

    // Active builders
    private var currentTrack: Track?
    private var currentSegment: TrackSegment?
    private var currentRoute: Route?
    private var currentPoint: TrackPoint?
    private var currentWaypoint: Waypoint?
    private var rawNodeStack: [RawNodeBuilder] = []
    private var rawNodeOwnerContext: Context = .gpx

    // Track whether the active raw node is an <extensions> subtree inside a point
    private var capturingPointExtensions = false

    init(fileName: String?) {
        self.fileName = fileName
        super.init()
    }

    private static func localName(_ elementName: String) -> String {
        if let colonIndex = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colonIndex)...]).lowercased()
        }
        return elementName.lowercased()
    }

    private var currentContext: Context {
        contextStack.last ?? .root
    }

    // MARK: XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        textBuffer = ""
        elementNameStack.append(elementName)
        let local = Self.localName(elementName)

        // If already capturing an arbitrary XML subtree, push another raw node
        if currentContext == .rawNode {
            rawNodeStack.append(RawNodeBuilder(name: elementName, attributes: attributeDict))
            return
        }

        switch currentContext {
        case .root:
            if local == "gpx" {
                sawGPXRoot = true
                preservation.version = attributeDict["version"]
                preservation.creator = attributeDict["creator"]
                preservation.rootAttributes = attributeDict
                metadata.creator = attributeDict["creator"]
                contextStack.append(.gpx)
            }

        case .gpx:
            switch local {
            case "metadata":
                contextStack.append(.metadata)
            case "wpt":
                currentWaypoint = makeWaypoint(attributes: attributeDict)
                contextStack.append(.waypoint)
            case "rte":
                currentRoute = Route(colorIndex: routes.count)
                contextStack.append(.route)
            case "trk":
                currentTrack = Track(colorIndex: tracks.count)
                contextStack.append(.track)
            // GPX 1.0 top-level metadata tags directly under <gpx>
            case "name", "desc", "author", "keywords", "time", "bounds":
                break
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .gpx)
            }

        case .metadata:
            switch local {
            case "author":
                contextStack.append(.metadataAuthor)
            case "copyright":
                if let author = attributeDict["author"], !author.isEmpty {
                    metadata.copyright = author
                }
                contextStack.append(.metadataCopyright)
            case "name", "desc", "time", "keywords", "bounds", "link":
                break
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .metadata)
            }

        case .metadataAuthor, .metadataCopyright:
            break

        case .waypoint:
            switch local {
            case "ele", "time", "name", "cmt", "desc", "sym", "type":
                break
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .waypoint)
            }

        case .route:
            switch local {
            case "rtept":
                currentPoint = makePoint(attributes: attributeDict)
                contextStack.append(.routePoint)
            case "name", "cmt", "desc", "type", "number":
                break
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .route)
            }

        case .track:
            switch local {
            case "trkseg":
                currentSegment = TrackSegment()
                contextStack.append(.trackSegment)
            case "name", "cmt", "desc", "type", "number":
                break
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .track)
            }

        case .trackSegment:
            switch local {
            case "trkpt":
                currentPoint = makePoint(attributes: attributeDict)
                contextStack.append(.trackPoint)
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: .trackSegment)
            }

        case .trackPoint, .routePoint:
            switch local {
            case "ele", "time", "name", "cmt", "desc", "sym", "speed", "course":
                break
            case "extensions":
                capturingPointExtensions = true
                beginRawNode(name: elementName, attributes: attributeDict, owner: currentContext)
            default:
                beginRawNode(name: elementName, attributes: attributeDict, owner: currentContext)
            }

        case .rawNode:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentContext == .rawNode {
            if !rawNodeStack.isEmpty {
                rawNodeStack[rawNodeStack.count - 1].text.append(string)
            }
        } else {
            textBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        defer {
            if !elementNameStack.isEmpty {
                elementNameStack.removeLast()
            }
            textBuffer = ""
        }

        let local = Self.localName(elementName)
        let trimmedText = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        // Handle raw XML node capture
        if currentContext == .rawNode {
            guard let finished = rawNodeStack.popLast() else {
                contextStack.removeLast()
                return
            }
            let builtNode = finished.build()

            if capturingPointExtensions {
                extractTelemetryFromExtensionLeaf(localName: local, text: builtNode.text)
            }

            if !rawNodeStack.isEmpty {
                rawNodeStack[rawNodeStack.count - 1].children.append(builtNode)
            } else {
                // Finished top-level raw node
                contextStack.removeLast()
                attachRawNode(builtNode, to: rawNodeOwnerContext)
                capturingPointExtensions = false
            }
            return
        }

        switch currentContext {
        case .root:
            break

        case .gpx:
            if local == "gpx" {
                contextStack.removeLast()
            } else if !trimmedText.isEmpty {
                // GPX 1.0 metadata fields directly inside <gpx>
                switch local {
                case "name": if metadata.name == nil { metadata.name = trimmedText }
                case "desc": if metadata.description == nil { metadata.description = trimmedText }
                case "author": if metadata.author == nil { metadata.author = trimmedText }
                case "keywords": if metadata.keywords == nil { metadata.keywords = trimmedText }
                case "time": if metadata.time == nil { metadata.time = FastISO8601.parse(trimmedText) }
                default: break
                }
            }

        case .metadata:
            if local == "metadata" {
                contextStack.removeLast()
            } else if !trimmedText.isEmpty {
                switch local {
                case "name": metadata.name = trimmedText
                case "desc": metadata.description = trimmedText
                case "keywords": metadata.keywords = trimmedText
                case "time": metadata.time = FastISO8601.parse(trimmedText)
                default: break
                }
            }

        case .metadataAuthor:
            if local == "author" {
                if metadata.author == nil && !trimmedText.isEmpty {
                    metadata.author = trimmedText
                }
                contextStack.removeLast()
            } else if local == "name", !trimmedText.isEmpty {
                metadata.author = trimmedText
            }

        case .metadataCopyright:
            if local == "copyright" {
                contextStack.removeLast()
            } else if local == "year", !trimmedText.isEmpty {
                if let existing = metadata.copyright {
                    metadata.copyright = "\(existing) (\(trimmedText))"
                } else {
                    metadata.copyright = trimmedText
                }
            }

        case .waypoint:
            if local == "wpt" {
                if let wp = currentWaypoint {
                    waypoints.append(wp)
                }
                currentWaypoint = nil
                contextStack.removeLast()
            } else if !trimmedText.isEmpty {
                switch local {
                case "ele": currentWaypoint?.elevation = Double(trimmedText)
                case "time": currentWaypoint?.timestamp = FastISO8601.parse(trimmedText)
                case "name": currentWaypoint?.name = trimmedText
                case "cmt": currentWaypoint?.comment = trimmedText
                case "desc": currentWaypoint?.description = trimmedText
                case "sym": currentWaypoint?.symbol = trimmedText
                case "type": currentWaypoint?.type = trimmedText
                default: break
                }
            }

        case .route:
            if local == "rte" {
                if let route = currentRoute {
                    routes.append(route)
                }
                currentRoute = nil
                contextStack.removeLast()
            } else if !trimmedText.isEmpty {
                switch local {
                case "name": currentRoute?.name = trimmedText
                case "cmt": currentRoute?.comment = trimmedText
                case "desc": currentRoute?.description = trimmedText
                case "type": currentRoute?.type = trimmedText
                case "number": currentRoute?.number = Int(trimmedText)
                default: break
                }
            }

        case .track:
            if local == "trk" {
                if let track = currentTrack {
                    tracks.append(track)
                }
                currentTrack = nil
                contextStack.removeLast()
            } else if !trimmedText.isEmpty {
                switch local {
                case "name": currentTrack?.name = trimmedText
                case "cmt": currentTrack?.comment = trimmedText
                case "desc": currentTrack?.description = trimmedText
                case "type": currentTrack?.type = trimmedText
                case "number": currentTrack?.number = Int(trimmedText)
                default: break
                }
            }

        case .trackSegment:
            if local == "trkseg" {
                if let segment = currentSegment {
                    currentTrack?.segments.append(segment)
                }
                currentSegment = nil
                contextStack.removeLast()
            }

        case .trackPoint:
            if local == "trkpt" {
                if let point = currentPoint {
                    currentSegment?.points.append(point)
                }
                currentPoint = nil
                contextStack.removeLast()
            } else {
                applyPointField(localName: local, text: trimmedText)
            }

        case .routePoint:
            if local == "rtept" {
                if let point = currentPoint {
                    currentRoute?.points.append(point)
                }
                currentPoint = nil
                contextStack.removeLast()
            } else {
                applyPointField(localName: local, text: trimmedText)
            }

        case .rawNode:
            break
        }
    }

    // MARK: Helpers

    private func beginRawNode(name: String, attributes: [String: String], owner: Context) {
        rawNodeOwnerContext = owner
        rawNodeStack.append(RawNodeBuilder(name: name, attributes: attributes))
        contextStack.append(.rawNode)
    }

    private func attachRawNode(_ node: XMLNode, to owner: Context) {
        switch owner {
        case .gpx:
            preservation.unrecognizedRootChildren.append(node)
        case .metadata:
            metadata.rawXMLChildren.append(node)
        case .waypoint:
            currentWaypoint?.rawXMLChildren.append(node)
        case .route:
            currentRoute?.rawXMLChildren.append(node)
        case .track:
            currentTrack?.rawXMLChildren.append(node)
        case .trackSegment:
            currentSegment?.rawXMLChildren.append(node)
        case .trackPoint, .routePoint:
            currentPoint?.rawXMLChildren.append(node)
        default:
            break
        }
    }

    private func makePoint(attributes: [String: String]) -> TrackPoint {
        var extra = attributes
        let latStr = extra.removeValue(forKey: "lat")
        let lonStr = extra.removeValue(forKey: "lon")
        var coord: TrackCoordinate?
        if let latStr, let lonStr, let lat = Double(latStr), let lon = Double(lonStr) {
            let candidate = TrackCoordinate(latitude: lat, longitude: lon)
            if candidate.isValid {
                coord = candidate
            }
        }
        return TrackPoint(coordinate: coord, extraAttributes: extra)
    }

    private func makeWaypoint(attributes: [String: String]) -> Waypoint? {
        var extra = attributes
        let latStr = extra.removeValue(forKey: "lat")
        let lonStr = extra.removeValue(forKey: "lon")
        guard let latStr, let lonStr, let lat = Double(latStr), let lon = Double(lonStr) else {
            warnings.append(ParseWarning(message: "Skipped waypoint with missing or invalid coordinates."))
            return nil
        }
        let coord = TrackCoordinate(latitude: lat, longitude: lon)
        guard coord.isValid else {
            warnings.append(ParseWarning(message: "Skipped waypoint with out-of-range coordinates (\(lat), \(lon))."))
            return nil
        }
        return Waypoint(coordinate: coord, extraAttributes: extra)
    }

    private func applyPointField(localName: String, text: String) {
        guard !text.isEmpty else { return }
        switch localName {
        case "ele": currentPoint?.elevation = Double(text)
        case "time": currentPoint?.timestamp = FastISO8601.parse(text)
        case "name": currentPoint?.name = text
        case "cmt": currentPoint?.comment = text
        case "desc": currentPoint?.description = text
        case "sym": currentPoint?.symbol = text
        case "speed": currentPoint?.speed = Double(text)
        case "course": currentPoint?.course = Double(text)
        default: break
        }
    }

    private func extractTelemetryFromExtensionLeaf(localName: String, text: String?) {
        guard let text, !text.isEmpty else { return }
        switch localName {
        case "hr", "heartrate", "heart_rate":
            if let val = Double(text) {
                currentPoint?.heartRate = Int(val.rounded())
            }
        case "cad", "cadence":
            if let val = Double(text) {
                currentPoint?.cadence = Int(val.rounded())
            }
        case "power", "watts", "powerinwatts":
            if let val = Double(text) {
                currentPoint?.power = Int(val.rounded())
            }
        case "atemp", "temp", "temperature":
            if let val = Double(text) {
                currentPoint?.temperature = val
            }
        case "speed":
            if currentPoint?.speed == nil, let val = Double(text) {
                currentPoint?.speed = val
            }
        case "course":
            if currentPoint?.course == nil, let val = Double(text) {
                currentPoint?.course = val
            }
        case "distance":
            if currentPoint?.distance == nil, let val = Double(text) {
                currentPoint?.distance = val
            }
        default:
            break
        }
    }

    func finalizeModel(
        parseSucceeded: Bool,
        parserError: Error?,
        line: Int,
        column: Int
    ) -> TrackDocumentModel {
        // Flush any partial in-progress track/segment/route recovered before truncation
        if let point = currentPoint {
            if currentSegment != nil {
                currentSegment?.points.append(point)
            } else if currentRoute != nil {
                currentRoute?.points.append(point)
            }
            currentPoint = nil
        }
        if let segment = currentSegment, !segment.points.isEmpty {
            currentTrack?.segments.append(segment)
            currentSegment = nil
        }
        if let track = currentTrack, !track.segments.isEmpty {
            tracks.append(track)
            currentTrack = nil
        }
        if let route = currentRoute, !route.points.isEmpty {
            routes.append(route)
            currentRoute = nil
        }
        if let waypoint = currentWaypoint {
            waypoints.append(waypoint)
            currentWaypoint = nil
        }

        if !parseSucceeded {
            let errDetail = parserError?.localizedDescription ?? "Unexpected end of XML"
            warnings.append(
                ParseWarning(
                    severity: .warning,
                    message: "GPX file appears truncated or malformed (line \(line), column \(column)). Showing recovered data.",
                    detail: errDetail
                )
            )
        }

        // Populate cumulative distances and derived speeds for GPX tracks & routes
        TrackAnalytics.populateDerivedMetrics(tracks: &tracks, routes: &routes)

        return TrackDocumentModel(
            format: .gpx,
            fileName: fileName,
            metadata: metadata,
            tracks: tracks,
            routes: routes,
            waypoints: waypoints,
            laps: [],
            sessions: [],
            warnings: warnings,
            gpxPreservation: preservation,
            fitPreservation: nil
        )
    }
}

// MARK: - Fast ISO-8601 Timestamp Parser

enum FastISO8601 {
    /// Parses standard GPX ISO-8601 timestamps (e.g. `2026-08-14T10:15:30Z`, `2026-08-14T10:15:30.250Z`,
    /// `2026-08-14T12:15:30+02:00`) quickly without allocating a formatter per point.
    static func parse(_ string: String) -> Date? {
        let bytes = Array(string.utf8)
        // Minimum length: "YYYY-MM-DDTHH:MM:SS" (19)
        guard bytes.count >= 19 else { return nil }
        guard bytes[4] == 45, bytes[7] == 45,
              (bytes[10] == 84 || bytes[10] == 116 || bytes[10] == 32),
              bytes[13] == 58, bytes[16] == 58 else {
            return fallbackParse(string)
        }

        guard let year = parseInt(bytes, 0, 4),
              let month = parseInt(bytes, 5, 2),
              let day = parseInt(bytes, 8, 2),
              let hour = parseInt(bytes, 11, 2),
              let minute = parseInt(bytes, 14, 2),
              let second = parseInt(bytes, 17, 2),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...60).contains(second) else {
            return fallbackParse(string)
        }

        var idx = 19
        var fractionalSeconds = 0.0

        // Optional fractional seconds (.123456)
        if idx < bytes.count, bytes[idx] == 46 {
            idx += 1
            var scale = 0.1
            while idx < bytes.count, bytes[idx] >= 48, bytes[idx] <= 57 {
                fractionalSeconds += Double(bytes[idx] - 48) * scale
                scale *= 0.1
                idx += 1
            }
        }

        // Optional timezone (Z, +HH:MM, -HH:MM, +HHMM, -HHMM)
        var tzOffsetSeconds = 0
        if idx < bytes.count {
            let tzByte = bytes[idx]
            if tzByte == 90 || tzByte == 122 { // 'Z' or 'z'
                tzOffsetSeconds = 0
            } else if tzByte == 43 || tzByte == 45 { // '+' or '-'
                let sign = (tzByte == 43) ? 1 : -1
                idx += 1
                guard let tzHour = parseInt(bytes, idx, 2) else {
                    return fallbackParse(string)
                }
                idx += 2
                if idx < bytes.count && bytes[idx] == 58 {
                    idx += 1
                }
                let tzMin = (idx + 2 <= bytes.count) ? (parseInt(bytes, idx, 2) ?? 0) : 0
                tzOffsetSeconds = sign * (tzHour * 3600 + tzMin * 60)
            }
        }

        // Convert civil date to Unix timestamp (Howard Hinnant's days_from_civil algorithm)
        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Double(days * 86_400 + hour * 3600 + minute * 60 + second - tzOffsetSeconds) + fractionalSeconds
        return Date(timeIntervalSince1970: seconds)
    }

    private static func parseInt(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> Int? {
        guard offset + count <= bytes.count else { return nil }
        var value = 0
        for i in 0..<count {
            let b = bytes[offset + i]
            guard b >= 48 && b <= 57 else { return nil }
            value = value * 10 + Int(b - 48)
        }
        return value
    }

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func fallbackParse(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}
