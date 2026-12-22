//
//  GPXWriter.swift
//  TrackCore
//

import Foundation

/// Lossless GPX 1.1 XML serializer that preserves original root attributes, namespaces,
/// custom XML nodes, point extensions, and metadata from `TrackDocumentModel`.
public enum GPXWriter {
    /// Serializes a `TrackDocumentModel` into UTF-8 GPX 1.1 XML data.
    public static func serialize(_ document: TrackDocumentModel) -> Data {
        Data(serializeToString(document).utf8)
    }

    /// Serializes a `TrackDocumentModel` into a formatted GPX 1.1 XML string.
    public static func serializeToString(_ document: TrackDocumentModel) -> String {
        var lines: [String] = []
        lines.reserveCapacity(max(64, document.allTrackPoints.count * 5))
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")

        let needsSyntheticGPXTPX = documentNeedsSyntheticGPXTPX(document)
        var rootAttrs = document.gpxPreservation?.rootAttributes ?? [:]
        if rootAttrs["version"] == nil {
            rootAttrs["version"] = document.gpxPreservation?.version ?? "1.1"
        }
        if rootAttrs["creator"] == nil {
            rootAttrs["creator"] = document.gpxPreservation?.creator ?? document.metadata.creator ?? "Track Editor"
        }
        if rootAttrs["xmlns"] == nil {
            rootAttrs["xmlns"] = "http://www.topografix.com/GPX/1/1"
        }
        if needsSyntheticGPXTPX && rootAttrs["xmlns:gpxtpx"] == nil {
            rootAttrs["xmlns:gpxtpx"] = "http://www.garmin.com/xmlschemas/TrackPointExtension/v1"
        }

        lines.append("<gpx\(formatAttributes(rootAttrs, priorityOrder: ["version", "creator", "xmlns"]))>")

        appendMetadata(document.metadata, to: &lines)

        for waypoint in document.waypoints {
            appendWaypoint(waypoint, to: &lines)
        }

        for route in document.routes {
            appendRoute(route, to: &lines)
        }

        for track in document.tracks {
            appendTrack(track, to: &lines)
        }

        if let rootExtras = document.gpxPreservation?.unrecognizedRootChildren {
            for node in rootExtras {
                appendXMLNode(node, indent: "  ", to: &lines)
            }
        }

        lines.append("</gpx>")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    // MARK: - Section Writers

    private static func appendMetadata(_ metadata: TrackMetadata, to lines: inout [String]) {
        let hasContent =
            (metadata.name?.isEmpty == false) ||
            (metadata.description?.isEmpty == false) ||
            (metadata.author?.isEmpty == false) ||
            (metadata.copyright?.isEmpty == false) ||
            metadata.time != nil ||
            (metadata.keywords?.isEmpty == false) ||
            !metadata.rawXMLChildren.isEmpty

        guard hasContent else { return }

        lines.append("  <metadata>")
        if let name = metadata.name, !name.isEmpty {
            lines.append("    <name>\(escapeText(name))</name>")
        }
        if let desc = metadata.description, !desc.isEmpty {
            lines.append("    <desc>\(escapeText(desc))</desc>")
        }
        if let author = metadata.author, !author.isEmpty {
            lines.append("    <author>")
            lines.append("      <name>\(escapeText(author))</name>")
            lines.append("    </author>")
        }
        if let copyright = metadata.copyright, !copyright.isEmpty {
            lines.append("    <copyright author=\"\(escapeAttribute(copyright))\"/>")
        }
        if let time = metadata.time {
            lines.append("    <time>\(formatISO8601(time))</time>")
        }
        if let keywords = metadata.keywords, !keywords.isEmpty {
            lines.append("    <keywords>\(escapeText(keywords))</keywords>")
        }
        for node in metadata.rawXMLChildren {
            appendXMLNode(node, indent: "    ", to: &lines)
        }
        lines.append("  </metadata>")
    }

    private static func appendWaypoint(_ waypoint: Waypoint, to lines: inout [String]) {
        var attrs = waypoint.extraAttributes
        attrs["lat"] = formatCoordinate(waypoint.coordinate.latitude)
        attrs["lon"] = formatCoordinate(waypoint.coordinate.longitude)

        var children: [String] = []
        if let ele = waypoint.elevation, ele.isFinite {
            children.append("    <ele>\(formatDecimal(ele, maxFractionDigits: 2))</ele>")
        }
        if let time = waypoint.timestamp {
            children.append("    <time>\(formatISO8601(time))</time>")
        }
        if let name = waypoint.name, !name.isEmpty {
            children.append("    <name>\(escapeText(name))</name>")
        }
        if let comment = waypoint.comment, !comment.isEmpty {
            children.append("    <cmt>\(escapeText(comment))</cmt>")
        }
        if let desc = waypoint.description, !desc.isEmpty {
            children.append("    <desc>\(escapeText(desc))</desc>")
        }
        if let symbol = waypoint.symbol, !symbol.isEmpty {
            children.append("    <sym>\(escapeText(symbol))</sym>")
        }
        if let type = waypoint.type, !type.isEmpty {
            children.append("    <type>\(escapeText(type))</type>")
        }
        for node in waypoint.rawXMLChildren {
            appendXMLNode(node, indent: "    ", to: &children)
        }

        let attrStr = formatAttributes(attrs, priorityOrder: ["lat", "lon"])
        if children.isEmpty {
            lines.append("  <wpt\(attrStr)/>")
        } else {
            lines.append("  <wpt\(attrStr)>")
            lines.append(contentsOf: children)
            lines.append("  </wpt>")
        }
    }

    private static func appendRoute(_ route: Route, to lines: inout [String]) {
        lines.append("  <rte>")
        if let name = route.name, !name.isEmpty {
            lines.append("    <name>\(escapeText(name))</name>")
        }
        if let comment = route.comment, !comment.isEmpty {
            lines.append("    <cmt>\(escapeText(comment))</cmt>")
        }
        if let desc = route.description, !desc.isEmpty {
            lines.append("    <desc>\(escapeText(desc))</desc>")
        }
        if let number = route.number {
            lines.append("    <number>\(number)</number>")
        }
        if let type = route.type, !type.isEmpty {
            lines.append("    <type>\(escapeText(type))</type>")
        }
        for node in route.rawXMLChildren {
            appendXMLNode(node, indent: "    ", to: &lines)
        }
        for point in route.points {
            appendPoint(point, tagName: "rtept", indent: "    ", to: &lines)
        }
        lines.append("  </rte>")
    }

    private static func appendTrack(_ track: Track, to lines: inout [String]) {
        lines.append("  <trk>")
        if let name = track.name, !name.isEmpty {
            lines.append("    <name>\(escapeText(name))</name>")
        }
        if let comment = track.comment, !comment.isEmpty {
            lines.append("    <cmt>\(escapeText(comment))</cmt>")
        }
        if let desc = track.description, !desc.isEmpty {
            lines.append("    <desc>\(escapeText(desc))</desc>")
        }
        if let number = track.number {
            lines.append("    <number>\(number)</number>")
        }
        if let type = track.type, !type.isEmpty {
            lines.append("    <type>\(escapeText(type))</type>")
        }
        for node in track.rawXMLChildren {
            appendXMLNode(node, indent: "    ", to: &lines)
        }
        for segment in track.segments {
            let validPoints = segment.points.filter { $0.coordinate != nil }
            guard !validPoints.isEmpty || !segment.rawXMLChildren.isEmpty else { continue }
            lines.append("    <trkseg>")
            for point in validPoints {
                appendPoint(point, tagName: "trkpt", indent: "      ", to: &lines)
            }
            for node in segment.rawXMLChildren {
                appendXMLNode(node, indent: "      ", to: &lines)
            }
            lines.append("    </trkseg>")
        }
        lines.append("  </trk>")
    }

    private static func appendPoint(
        _ point: TrackPoint,
        tagName: String,
        indent: String,
        to lines: inout [String]
    ) {
        guard let coordinate = point.coordinate else { return }

        var attrs = point.extraAttributes
        attrs["lat"] = formatCoordinate(coordinate.latitude)
        attrs["lon"] = formatCoordinate(coordinate.longitude)

        let childIndent = indent + "  "
        var children: [String] = []

        if let ele = point.elevation, ele.isFinite {
            children.append("\(childIndent)<ele>\(formatDecimal(ele, maxFractionDigits: 2))</ele>")
        }
        if let time = point.timestamp {
            children.append("\(childIndent)<time>\(formatISO8601(time))</time>")
        }
        if let name = point.name, !name.isEmpty {
            children.append("\(childIndent)<name>\(escapeText(name))</name>")
        }
        if let comment = point.comment, !comment.isEmpty {
            children.append("\(childIndent)<cmt>\(escapeText(comment))</cmt>")
        }
        if let desc = point.description, !desc.isEmpty {
            children.append("\(childIndent)<desc>\(escapeText(desc))</desc>")
        }
        if let symbol = point.symbol, !symbol.isEmpty {
            children.append("\(childIndent)<sym>\(escapeText(symbol))</sym>")
        }

        for node in point.rawXMLChildren {
            appendXMLNode(node, indent: childIndent, to: &children)
        }

        if !hasRawExtensions(point) && hasSyntheticTelemetry(point) {
            appendSyntheticExtensions(for: point, indent: childIndent, to: &children)
        }

        let attrStr = formatAttributes(attrs, priorityOrder: ["lat", "lon"])
        if children.isEmpty {
            lines.append("\(indent)<\(tagName)\(attrStr)/>")
        } else {
            lines.append("\(indent)<\(tagName)\(attrStr)>")
            lines.append(contentsOf: children)
            lines.append("\(indent)</\(tagName)>")
        }
    }

    private static func appendSyntheticExtensions(
        for point: TrackPoint,
        indent: String,
        to lines: inout [String]
    ) {
        let innerIndent = indent + "  "
        let leafIndent = innerIndent + "  "
        lines.append("\(indent)<extensions>")

        let hasTPX = point.heartRate != nil || point.cadence != nil || point.temperature != nil
        if hasTPX {
            lines.append("\(innerIndent)<gpxtpx:TrackPointExtension>")
            if let temp = point.temperature, temp.isFinite {
                lines.append("\(leafIndent)<gpxtpx:atemp>\(formatDecimal(temp, maxFractionDigits: 1))</gpxtpx:atemp>")
            }
            if let hr = point.heartRate {
                lines.append("\(leafIndent)<gpxtpx:hr>\(hr)</gpxtpx:hr>")
            }
            if let cad = point.cadence {
                lines.append("\(leafIndent)<gpxtpx:cad>\(cad)</gpxtpx:cad>")
            }
            lines.append("\(innerIndent)</gpxtpx:TrackPointExtension>")
        }
        if let power = point.power {
            lines.append("\(innerIndent)<power>\(power)</power>")
        }
        lines.append("\(indent)</extensions>")
    }

    private static func appendXMLNode(_ node: XMLNode, indent: String, to lines: inout [String]) {
        let attrStr = formatAttributes(node.attributes, priorityOrder: [])
        let hasText = (node.text?.isEmpty == false)
        let hasChildren = !node.children.isEmpty

        if !hasText && !hasChildren {
            lines.append("\(indent)<\(node.name)\(attrStr)/>")
        } else if hasText && !hasChildren, let text = node.text {
            lines.append("\(indent)<\(node.name)\(attrStr)>\(escapeText(text))</\(node.name)>")
        } else {
            lines.append("\(indent)<\(node.name)\(attrStr)>")
            if let text = node.text, !text.isEmpty {
                lines.append("\(indent)  \(escapeText(text))")
            }
            for child in node.children {
                appendXMLNode(child, indent: indent + "  ", to: &lines)
            }
            lines.append("\(indent)</\(node.name)>")
        }
    }

    // MARK: - Helpers

    private static func hasRawExtensions(_ point: TrackPoint) -> Bool {
        point.rawXMLChildren.contains { node in
            let lower = node.name.lowercased()
            return lower == "extensions" || lower.hasSuffix(":extensions")
        }
    }

    private static func hasSyntheticTelemetry(_ point: TrackPoint) -> Bool {
        point.heartRate != nil || point.cadence != nil || point.power != nil || point.temperature != nil
    }

    private static func documentNeedsSyntheticGPXTPX(_ document: TrackDocumentModel) -> Bool {
        for track in document.tracks {
            for segment in track.segments {
                for point in segment.points where !hasRawExtensions(point) {
                    if point.heartRate != nil || point.cadence != nil || point.temperature != nil {
                        return true
                    }
                }
            }
        }
        for route in document.routes {
            for point in route.points where !hasRawExtensions(point) {
                if point.heartRate != nil || point.cadence != nil || point.temperature != nil {
                    return true
                }
            }
        }
        return false
    }

    private static func formatAttributes(_ attributes: [String: String], priorityOrder: [String]) -> String {
        guard !attributes.isEmpty else { return "" }
        var orderedKeys: [String] = []
        for key in priorityOrder where attributes[key] != nil {
            orderedKeys.append(key)
        }
        let remaining = attributes.keys
            .filter { !priorityOrder.contains($0) }
            .sorted()
        orderedKeys.append(contentsOf: remaining)

        var result = ""
        for key in orderedKeys {
            guard let value = attributes[key] else { continue }
            result += " \(key)=\"\(escapeAttribute(value))\""
        }
        return result
    }

    private static func formatCoordinate(_ value: Double) -> String {
        formatDecimal(value, maxFractionDigits: 7)
    }

    private static func formatDecimal(_ value: Double, maxFractionDigits: Int) -> String {
        let normalized = (value == 0) ? 0.0 : value
        let formatted = String(format: "%.\(maxFractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), normalized)
        guard formatted.contains(".") else { return formatted }
        var trimmed = formatted
        while trimmed.last == "0" {
            trimmed.removeLast()
        }
        if trimmed.last == "." {
            trimmed.removeLast()
        }
        return trimmed == "-0" ? "0" : trimmed
    }

    private static func formatISO8601(_ date: Date) -> String {
        let interval = date.timeIntervalSince1970
        let wholeSeconds = floor(interval)
        let millis = Int(((interval - wholeSeconds) * 1000.0).rounded())

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if millis > 0 && millis < 1000 {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        } else {
            formatter.formatOptions = [.withInternetDateTime]
        }
        return formatter.string(from: date)
    }

    private static func escapeText(_ string: String) -> String {
        var escaped = string
        escaped = escaped.replacingOccurrences(of: "&", with: "&amp;")
        escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
        escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
        return escaped
    }

    private static func escapeAttribute(_ string: String) -> String {
        var escaped = escapeText(string)
        escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;")
        escaped = escaped.replacingOccurrences(of: "'", with: "&apos;")
        return escaped
    }
}
