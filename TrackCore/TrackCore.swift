//
//  TrackCore.swift
//  TrackCore
//

import Foundation
import UniformTypeIdentifiers

public extension UTType {
    /// GPS Exchange Format (.gpx)
    static let gpx = UTType(importedAs: "com.topografix.gpx")

    /// Garmin Flexible and Interoperable Data Transfer (.fit)
    static let fit = UTType(importedAs: "com.garmin.fit")

    /// All track file types supported by TrackCore.
    static let supportedTrackTypes: [UTType] = [.gpx, .fit]
}

public enum TrackParseError: LocalizedError, Sendable, Equatable {
    case emptyFile
    case unsupportedFormat(String)
    case invalidGPX(String)
    case invalidFIT(String)

    public var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The file is empty."
        case .unsupportedFormat(let detail):
            return "Unsupported file format: \(detail)"
        case .invalidGPX(let detail):
            return "Could not parse GPX file: \(detail)"
        case .invalidFIT(let detail):
            return "Could not parse Garmin FIT file: \(detail)"
        }
    }
}

public enum TrackParser {
    /// Parses either a GPX or Garmin FIT file from raw bytes, automatically detecting the format.
    public static func parse(
        data: Data,
        fileName: String? = nil,
        contentType: UTType? = nil
    ) throws -> TrackDocumentModel {
        guard !data.isEmpty else {
            throw TrackParseError.emptyFile
        }

        let detectedFormat = detectFormat(data: data, fileName: fileName, contentType: contentType)
        switch detectedFormat {
        case .fit:
            return try FITParser.parse(data: data, fileName: fileName)
        case .gpx:
            return try GPXParser.parse(data: data, fileName: fileName)
        case nil:
            throw TrackParseError.unsupportedFormat(fileName ?? "unknown file")
        }
    }

    /// Reads and parses a GPX or Garmin FIT file from disk.
    public static func parse(url: URL) throws -> TrackDocumentModel {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        return try parse(data: data, fileName: url.lastPathComponent, contentType: contentType)
    }

    /// Detects whether raw bytes represent a Garmin FIT or GPX file.
    public static func detectFormat(
        data: Data,
        fileName: String? = nil,
        contentType: UTType? = nil
    ) -> TrackFileFormat? {
        // 1. Check FIT binary signature (".FIT" at bytes 8..<12, header size 12 or 14)
        if FITParser.looksLikeFIT(data: data) {
            return .fit
        }

        // 2. Check explicit UTType
        if let contentType {
            if contentType.conforms(to: .fit) { return .fit }
            if contentType.conforms(to: .gpx) { return .gpx }
        }

        // 3. Check file extension
        if let ext = fileName.map({ URL(fileURLWithPath: $0).pathExtension.lowercased() }) {
            if ext == "fit" { return .fit }
            if ext == "gpx" { return .gpx }
        }

        // 4. Sniff XML / GPX prefix
        let prefixCount = min(data.count, 512)
        if let prefix = String(data: data.prefix(prefixCount), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
            if prefix.hasPrefix("<?xml") || prefix.contains("<gpx") {
                return .gpx
            }
        }

        return nil
    }
}
