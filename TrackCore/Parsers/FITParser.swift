//
//  FITParser.swift
//  TrackCore
//

import Foundation

public enum FITParser {
    /// FIT epoch: December 31, 1989 00:00:00 UTC (Unix timestamp 631065600).
    public static let fitEpochOffset: TimeInterval = 631_065_600.0

    /// Conversion factor from FIT semicircles (sint32) to WGS84 degrees.
    public static let semicircleToDegrees: Double = 180.0 / 2_147_483_648.0

    /// Standard Garmin FIT 4-bit CRC-16 lookup table.
    private static let crcTable: [UInt16] = [
        0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
        0xA001, 0x6C00, 0x7800, 0xB400, 0x5000, 0x9C01, 0x8801, 0x4400
    ]

    /// Computes the Garmin FIT CRC-16 over a byte range.
    public static func crc16(_ data: Data, range: Range<Int>? = nil) -> UInt16 {
        let bounds = range ?? (0..<data.count)
        guard bounds.lowerBound >= 0, bounds.upperBound <= data.count else { return 0 }

        var crc: UInt16 = 0
        data.withUnsafeBytes { rawBuffer in
            guard let ptr = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in bounds {
                let byte = ptr[i]
                var tmp = crcTable[Int(crc & 0x0F)]
                crc = (crc >> 4) & 0x0FFF
                crc = crc ^ tmp ^ crcTable[Int(byte & 0x0F)]

                tmp = crcTable[Int(crc & 0x0F)]
                crc = (crc >> 4) & 0x0FFF
                crc = crc ^ tmp ^ crcTable[Int((byte >> 4) & 0x0F)]
            }
        }
        return crc
    }

    /// Fast check for the 12/14-byte FIT header and `.FIT` ASCII signature at offset 8..<12.
    public static func looksLikeFIT(data: Data, at offset: Int = 0) -> Bool {
        guard offset >= 0, offset + 12 <= data.count else { return false }
        let headerSize = Int(data[offset])
        guard headerSize >= 12, offset + headerSize <= data.count else { return false }
        return data[offset + 8] == 0x2E && // '.'
               data[offset + 9] == 0x46 && // 'F'
               data[offset + 10] == 0x49 && // 'I'
               data[offset + 11] == 0x54    // 'T'
    }

    /// Parses a binary Garmin FIT file (including chained FIT files, compressed timestamps,
    /// developer data fields, activities, courses, and saved locations).
    public static func parse(data: Data, fileName: String? = nil) throws -> TrackDocumentModel {
        guard !data.isEmpty else {
            throw TrackParseError.emptyFile
        }
        guard looksLikeFIT(data: data, at: 0) else {
            throw TrackParseError.invalidFIT("Missing .FIT header signature.")
        }

        var decoder = FITStreamDecoder(data: data, fileName: fileName)
        return try decoder.decodeAllChainedFiles()
    }
}

// MARK: - Internal Decoder

private struct FITFieldDefinition {
    let fieldDefNum: UInt8
    let size: UInt8
    let baseType: UInt8
}

private struct FITDevFieldDefinition {
    let fieldNumber: UInt8
    let size: UInt8
    let developerDataIndex: UInt8
}

private struct FITMessageDefinition {
    let globalMessageNumber: UInt16
    let isBigEndian: Bool
    let fields: [FITFieldDefinition]
    let developerFields: [FITDevFieldDefinition]
}

private struct FITStreamDecoder {
    let data: Data
    let fileName: String?

    var metadata = TrackMetadata()
    var tracks: [Track] = []
    var routes: [Route] = []
    var waypoints: [Waypoint] = []
    var laps: [LapSummary] = []
    var sessions: [SessionSummary] = []
    var warnings: [ParseWarning] = []
    var preservation = FITRawPreservation()

    // Per-chained-file accumulators
    private var currentFileType: UInt8?
    private var currentCourseName: String?
    private var currentRecords: [TrackPoint] = []
    private var lastFullTimestamp: UInt32 = 0

    // Developer field lookup: (developerDataIndex, fieldDefNum) -> FITFieldDescription
    private var fieldDescriptionMap: [UInt16: FITFieldDescription] = [:]

    init(data: Data, fileName: String?) {
        self.data = data
        self.fileName = fileName
    }

    mutating func decodeAllChainedFiles() throws -> TrackDocumentModel {
        var offset = 0
        var fileIndex = 0

        while offset < data.count {
            if !FITParser.looksLikeFIT(data: data, at: offset) {
                if fileIndex == 0 {
                    throw TrackParseError.invalidFIT("Invalid FIT file header at byte \(offset).")
                } else {
                    let trailingBytes = data.count - offset
                    warnings.append(
                        ParseWarning(
                            severity: .warning,
                            message: "Ignored \(trailingBytes) trailing bytes after chained FIT file #\(fileIndex)."
                        )
                    )
                    break
                }
            }

            let nextOffset = decodeSingleFITFile(at: offset, fileIndex: fileIndex)
            fileIndex += 1

            if nextOffset <= offset {
                break
            }
            offset = nextOffset
        }

        preservation.chainedFileCount = fileIndex

        // Populate derived metrics (e.g. fill distance if records lacked it)
        TrackAnalytics.populateDerivedMetrics(tracks: &tracks, routes: &routes)

        return TrackDocumentModel(
            format: .fit,
            fileName: fileName,
            metadata: metadata,
            tracks: tracks,
            routes: routes,
            waypoints: waypoints,
            laps: laps,
            sessions: sessions,
            warnings: warnings,
            gpxPreservation: nil,
            fitPreservation: preservation
        )
    }

    private mutating func decodeSingleFITFile(at fileStart: Int, fileIndex: Int) -> Int {
        currentFileType = nil
        currentCourseName = nil
        currentRecords = []
        lastFullTimestamp = 0

        let headerSize = Int(data[fileStart])
        let protocolVersion = data[fileStart + 1]
        let profileVersion = readUInt16(at: fileStart + 2, bigEndian: false)
        let declaredDataSize = Int(readUInt32(at: fileStart + 4, bigEndian: false))

        if fileIndex == 0 {
            preservation.protocolVersion = protocolVersion
            preservation.profileVersion = profileVersion
        }

        // Validate optional 2-byte header CRC (bytes 12..<14)
        if headerSize >= 14, fileStart + 14 <= data.count {
            let storedHeaderCRC = readUInt16(at: fileStart + 12, bigEndian: false)
            if storedHeaderCRC != 0 {
                let computedHeaderCRC = FITParser.crc16(data, range: fileStart..<(fileStart + 12))
                if storedHeaderCRC != computedHeaderCRC {
                    warnings.append(
                        ParseWarning(
                            message: "FIT header CRC mismatch in file #\(fileIndex + 1). Continuing with best-effort decoding.",
                            detail: String(format: "Expected 0x%04X, computed 0x%04X", storedHeaderCRC, computedHeaderCRC)
                        )
                    )
                }
            }
        }

        let dataStart = fileStart + headerSize
        let declaredDataEnd = dataStart + declaredDataSize
        let actualDataEnd: Int

        if declaredDataEnd > data.count {
            actualDataEnd = data.count
            warnings.append(
                ParseWarning(
                    message: "FIT file #\(fileIndex + 1) appears truncated (\(data.count - dataStart) of \(declaredDataSize) data bytes available). Showing decoded records."
                )
            )
        } else {
            actualDataEnd = declaredDataEnd

            // Validate trailing 2-byte file CRC
            if declaredDataEnd + 2 <= data.count {
                let storedCRC = readUInt16(at: declaredDataEnd, bigEndian: false)
                let computedFull = FITParser.crc16(data, range: fileStart..<declaredDataEnd)
                let computedDataOnly = FITParser.crc16(data, range: dataStart..<declaredDataEnd)
                if storedCRC != computedFull && storedCRC != computedDataOnly {
                    warnings.append(
                        ParseWarning(
                            message: "FIT file CRC mismatch in file #\(fileIndex + 1). Showing decoded records.",
                            detail: String(format: "Stored 0x%04X, computed 0x%04X", storedCRC, computedFull)
                        )
                    )
                }
            } else {
                warnings.append(
                    ParseWarning(
                        message: "FIT file #\(fileIndex + 1) is missing its trailing 2-byte CRC checksum."
                    )
                )
            }
        }

        // Decode data record stream
        var localDefinitions: [UInt8: FITMessageDefinition] = [:]
        var cursor = dataStart

        while cursor < actualDataEnd {
            let recordHeader = data[cursor]
            cursor += 1

            let isCompressedTimestamp = (recordHeader & 0x80) != 0
            if isCompressedTimestamp {
                let localType = (recordHeader >> 5) & 0x03
                let timeOffset = UInt32(recordHeader & 0x1F)
                let reconstructedTimestamp = reconstructCompressedTimestamp(timeOffset: timeOffset)

                guard let definition = localDefinitions[localType] else {
                    warnings.append(
                        ParseWarning(
                            message: "Encountered compressed-timestamp message for undefined local type \(localType) at byte \(cursor - 1). Stopped decoding this section."
                        )
                    )
                    break
                }

                guard decodeDataMessage(
                    definition: definition,
                    localMessageType: localType,
                    isCompressedTimestamp: true,
                    syntheticTimestamp: reconstructedTimestamp,
                    fileIndex: fileIndex,
                    cursor: &cursor,
                    dataEnd: actualDataEnd
                ) else {
                    break
                }
            } else if (recordHeader & 0x40) != 0 {
                // Definition Message
                let hasDeveloperData = (recordHeader & 0x20) != 0
                let localType = recordHeader & 0x0F

                // Need at least 5 bytes: reserved(1), arch(1), globalMsgNum(2), numFields(1)
                guard cursor + 5 <= actualDataEnd else {
                    warnings.append(ParseWarning(message: "Truncated FIT definition message at byte \(cursor - 1)."))
                    break
                }

                // let reserved = data[cursor]
                let architecture = data[cursor + 1]
                let isBigEndian = (architecture == 1)
                let globalMsgNum = readUInt16(at: cursor + 2, bigEndian: isBigEndian)
                let fieldCount = Int(data[cursor + 4])
                cursor += 5

                guard cursor + fieldCount * 3 <= actualDataEnd else {
                    warnings.append(ParseWarning(message: "Truncated FIT field definitions at byte \(cursor)."))
                    break
                }

                var fields: [FITFieldDefinition] = []
                fields.reserveCapacity(fieldCount)
                for _ in 0..<fieldCount {
                    fields.append(
                        FITFieldDefinition(
                            fieldDefNum: data[cursor],
                            size: data[cursor + 1],
                            baseType: data[cursor + 2]
                        )
                    )
                    cursor += 3
                }

                var devFields: [FITDevFieldDefinition] = []
                if hasDeveloperData {
                    guard cursor < actualDataEnd else {
                        warnings.append(ParseWarning(message: "Truncated FIT developer field count at byte \(cursor)."))
                        break
                    }
                    let devFieldCount = Int(data[cursor])
                    cursor += 1

                    guard cursor + devFieldCount * 3 <= actualDataEnd else {
                        warnings.append(ParseWarning(message: "Truncated FIT developer field definitions at byte \(cursor)."))
                        break
                    }
                    devFields.reserveCapacity(devFieldCount)
                    for _ in 0..<devFieldCount {
                        devFields.append(
                            FITDevFieldDefinition(
                                fieldNumber: data[cursor],
                                size: data[cursor + 1],
                                developerDataIndex: data[cursor + 2]
                            )
                        )
                        cursor += 3
                    }
                }

                localDefinitions[localType] = FITMessageDefinition(
                    globalMessageNumber: globalMsgNum,
                    isBigEndian: isBigEndian,
                    fields: fields,
                    developerFields: devFields
                )
            } else {
                // Normal Data Message
                let localType = recordHeader & 0x0F
                guard let definition = localDefinitions[localType] else {
                    warnings.append(
                        ParseWarning(
                            message: "Encountered data message for undefined local type \(localType) at byte \(cursor - 1). Stopped decoding this section."
                        )
                    )
                    break
                }

                guard decodeDataMessage(
                    definition: definition,
                    localMessageType: localType,
                    isCompressedTimestamp: false,
                    syntheticTimestamp: nil,
                    fileIndex: fileIndex,
                    cursor: &cursor,
                    dataEnd: actualDataEnd
                ) else {
                    break
                }
            }
        }

        // Flush this chained file's records into a Track (or Route if course without timestamps)
        if !currentRecords.isEmpty {
            let trackName = currentCourseName
                ?? metadata.name
                ?? metadata.sport
                ?? (fileIndex > 0 ? "Part \(fileIndex + 1)" : nil)
            let track = Track(
                name: trackName,
                type: metadata.sport,
                number: tracks.count + 1,
                colorIndex: tracks.count,
                segments: [TrackSegment(points: currentRecords)]
            )
            tracks.append(track)
        }

        // Next chained file starts immediately after the 2-byte file CRC
        let nextFileOffset = declaredDataEnd + 2
        return min(nextFileOffset, data.count)
    }

    private mutating func reconstructCompressedTimestamp(timeOffset: UInt32) -> UInt32 {
        let lower5 = lastFullTimestamp & 0x1F
        let reconstructed: UInt32
        if timeOffset >= lower5 {
            reconstructed = (lastFullTimestamp & ~UInt32(0x1F)) + timeOffset
        } else {
            reconstructed = (lastFullTimestamp & ~UInt32(0x1F)) + timeOffset + 0x20
        }
        lastFullTimestamp = reconstructed
        return reconstructed
    }

    private mutating func decodeDataMessage(
        definition: FITMessageDefinition,
        localMessageType: UInt8,
        isCompressedTimestamp: Bool,
        syntheticTimestamp: UInt32?,
        fileIndex: Int,
        cursor: inout Int,
        dataEnd: Int
    ) -> Bool {
        let nativePayloadSize = definition.fields.reduce(0) { $0 + Int($1.size) }
        let devPayloadSize = definition.developerFields.reduce(0) { $0 + Int($1.size) }
        let totalPayloadSize = nativePayloadSize + devPayloadSize

        guard cursor + totalPayloadSize <= dataEnd else {
            warnings.append(
                ParseWarning(
                    message: "Truncated FIT message (global #\(definition.globalMessageNumber)) at byte \(cursor). Decoded prior records."
                )
            )
            return false
        }

        var rawFields: [FITRawField] = []
        rawFields.reserveCapacity(definition.fields.count)
        var fieldLookup: [UInt8: (FITFieldDefinition, Data)] = [:]
        fieldLookup.reserveCapacity(definition.fields.count)

        for fieldDef in definition.fields {
            let size = Int(fieldDef.size)
            let bytes = data.subdata(in: cursor..<(cursor + size))
            cursor += size
            rawFields.append(FITRawField(fieldDefinitionNumber: fieldDef.fieldDefNum, baseType: fieldDef.baseType, rawBytes: bytes))
            fieldLookup[fieldDef.fieldDefNum] = (fieldDef, bytes)
        }

        var rawDevFields: [FITRawDeveloperField] = []
        rawDevFields.reserveCapacity(definition.developerFields.count)
        for devDef in definition.developerFields {
            let size = Int(devDef.size)
            let bytes = data.subdata(in: cursor..<(cursor + size))
            cursor += size
            rawDevFields.append(
                FITRawDeveloperField(
                    developerDataIndex: devDef.developerDataIndex,
                    fieldNumber: devDef.fieldNumber,
                    rawBytes: bytes
                )
            )
        }

        // Preserve raw message losslessly
        preservation.messages.append(
            FITRawMessage(
                fileIndex: fileIndex,
                globalMessageNumber: definition.globalMessageNumber,
                localMessageType: localMessageType,
                isBigEndian: definition.isBigEndian,
                isCompressedTimestamp: isCompressedTimestamp,
                fields: rawFields,
                developerFields: rawDevFields
            )
        )

        // Update reference timestamp from field 253 whenever present
        if let ts = decodeUInt32(fieldLookup[253], bigEndian: definition.isBigEndian) {
            lastFullTimestamp = ts
        }

        let effectiveTimestamp: UInt32? = syntheticTimestamp ?? decodeUInt32(fieldLookup[253], bigEndian: definition.isBigEndian)

        // Semantic dispatch by Garmin Global Message Number
        switch definition.globalMessageNumber {
        case 0: // file_id
            decodeFileID(fieldLookup, bigEndian: definition.isBigEndian)
        case 18: // session
            decodeSession(fieldLookup, bigEndian: definition.isBigEndian, timestamp: effectiveTimestamp)
        case 19: // lap
            decodeLap(fieldLookup, bigEndian: definition.isBigEndian, timestamp: effectiveTimestamp)
        case 20: // record
            decodeRecord(
                fieldLookup,
                developerFields: rawDevFields,
                bigEndian: definition.isBigEndian,
                timestamp: effectiveTimestamp
            )
        case 29: // location (saved waypoint)
            decodeLocation(fieldLookup, bigEndian: definition.isBigEndian, timestamp: effectiveTimestamp)
        case 31: // course
            decodeCourse(fieldLookup, bigEndian: definition.isBigEndian)
        case 32: // course_point
            decodeCoursePoint(fieldLookup, bigEndian: definition.isBigEndian, timestamp: effectiveTimestamp)
        case 206: // field_description
            decodeFieldDescription(fieldLookup, bigEndian: definition.isBigEndian)
        case 207: // developer_data_id
            decodeDeveloperDataID(fieldLookup, bigEndian: definition.isBigEndian)
        default:
            break
        }

        return true
    }

    // MARK: Semantic Message Decoders

    private mutating func decodeFileID(_ fields: [UInt8: (FITFieldDefinition, Data)], bigEndian: Bool) {
        if let fileType = decodeUInt8(fields[0]) {
            currentFileType = fileType
        }
        if let mfg = decodeUInt16(fields[1], bigEndian: bigEndian), metadata.manufacturer == nil {
            metadata.manufacturer = FITLookupTables.manufacturerName(mfg)
        }
        if let product = decodeUInt16(fields[2], bigEndian: bigEndian), metadata.product == nil {
            metadata.product = "Product \(product)"
        }
        if let created = decodeUInt32(fields[4], bigEndian: bigEndian), metadata.time == nil {
            metadata.time = fitDate(created)
        }
        if let prodName = decodeString(fields[8]), !prodName.isEmpty {
            metadata.product = prodName
        }
    }

    private mutating func decodeCourse(_ fields: [UInt8: (FITFieldDefinition, Data)], bigEndian: Bool) {
        if let sport = decodeUInt8(fields[4]), metadata.sport == nil {
            metadata.sport = FITLookupTables.sportName(sport)
        }
        if let name = decodeString(fields[5]), !name.isEmpty {
            currentCourseName = name
            if metadata.name == nil {
                metadata.name = name
            }
        }
        if let subSport = decodeUInt8(fields[7]), metadata.subSport == nil {
            metadata.subSport = FITLookupTables.subSportName(subSport)
        }
    }

    private mutating func decodeCoursePoint(
        _ fields: [UInt8: (FITFieldDefinition, Data)],
        bigEndian: Bool,
        timestamp: UInt32?
    ) {
        guard let latRaw = decodeSInt32(fields[2], bigEndian: bigEndian),
              let lonRaw = decodeSInt32(fields[3], bigEndian: bigEndian) else {
            return
        }
        let coord = TrackCoordinate(
            latitude: Double(latRaw) * FITParser.semicircleToDegrees,
            longitude: Double(lonRaw) * FITParser.semicircleToDegrees
        )
        guard coord.isValid else { return }

        let distance = decodeUInt32(fields[4], bigEndian: bigEndian).map { Double($0) / 100.0 }
        let pointType = decodeUInt8(fields[5]).map { FITLookupTables.coursePointType($0) }
        let name = decodeString(fields[6])

        waypoints.append(
            Waypoint(
                coordinate: coord,
                timestamp: timestamp.map(fitDate),
                name: name ?? pointType,
                symbol: pointType,
                type: pointType,
                distance: distance
            )
        )
    }

    private mutating func decodeLocation(
        _ fields: [UInt8: (FITFieldDefinition, Data)],
        bigEndian: Bool,
        timestamp: UInt32?
    ) {
        guard let latRaw = decodeSInt32(fields[1], bigEndian: bigEndian),
              let lonRaw = decodeSInt32(fields[2], bigEndian: bigEndian) else {
            return
        }
        let coord = TrackCoordinate(
            latitude: Double(latRaw) * FITParser.semicircleToDegrees,
            longitude: Double(lonRaw) * FITParser.semicircleToDegrees
        )
        guard coord.isValid else { return }

        let name = decodeString(fields[0])
        let symbol = decodeUInt16(fields[3], bigEndian: bigEndian).map { "symbol_\($0)" }
        let altitude = decodeUInt16(fields[4], bigEndian: bigEndian).map { Double($0) / 5.0 - 500.0 }
        let description = decodeString(fields[6])

        waypoints.append(
            Waypoint(
                coordinate: coord,
                elevation: altitude,
                timestamp: timestamp.map(fitDate),
                name: name,
                description: description,
                symbol: symbol,
                type: "Location"
            )
        )
    }

    private mutating func decodeRecord(
        _ fields: [UInt8: (FITFieldDefinition, Data)],
        developerFields: [FITRawDeveloperField],
        bigEndian: Bool,
        timestamp: UInt32?
    ) {
        var coord: TrackCoordinate?
        if let latRaw = decodeSInt32(fields[0], bigEndian: bigEndian),
           let lonRaw = decodeSInt32(fields[1], bigEndian: bigEndian) {
            let candidate = TrackCoordinate(
                latitude: Double(latRaw) * FITParser.semicircleToDegrees,
                longitude: Double(lonRaw) * FITParser.semicircleToDegrees
            )
            if candidate.isValid {
                coord = candidate
            }
        }

        // Prefer enhanced_altitude (78, uint32) over altitude (2, uint16)
        var elevation: Double?
        if let enhAlt = decodeUInt32(fields[78], bigEndian: bigEndian) {
            elevation = Double(enhAlt) / 5.0 - 500.0
        } else if let alt = decodeUInt16(fields[2], bigEndian: bigEndian) {
            elevation = Double(alt) / 5.0 - 500.0
        }

        let heartRate = decodeUInt8(fields[3]).map(Int.init)
        let cadence = decodeUInt8(fields[4]).map(Int.init)
        let distance = decodeUInt32(fields[5], bigEndian: bigEndian).map { Double($0) / 100.0 }

        // Prefer enhanced_speed (73, uint32) over speed (6, uint16)
        var speed: Double?
        if let enhSpd = decodeUInt32(fields[73], bigEndian: bigEndian) {
            speed = Double(enhSpd) / 1000.0
        } else if let spd = decodeUInt16(fields[6], bigEndian: bigEndian) {
            speed = Double(spd) / 1000.0
        }

        var power = decodeUInt16(fields[7], bigEndian: bigEndian).map(Int.init)
        let temperature = decodeSInt8(fields[13]).map(Double.init)

        // Check developer fields for well-known metrics (e.g. Stryd running power) if native missing
        var extraAttributes: [String: String] = [:]
        for devField in developerFields {
            let key = (UInt16(devField.developerDataIndex) << 8) | UInt16(devField.fieldNumber)
            guard let desc = fieldDescriptionMap[key] else { continue }
            if let numericValue = decodeDeveloperNumericValue(devField.rawBytes, description: desc, bigEndian: bigEndian) {
                let name = desc.fieldName ?? "dev_\(devField.developerDataIndex)_\(devField.fieldNumber)"
                extraAttributes[name] = String(format: "%.2f", numericValue)
                if power == nil, name.lowercased().contains("power") {
                    power = Int(numericValue.rounded())
                }
            }
        }

        let point = TrackPoint(
            coordinate: coord,
            elevation: elevation,
            timestamp: timestamp.map(fitDate),
            distance: distance,
            speed: speed,
            heartRate: heartRate,
            cadence: cadence,
            power: power,
            temperature: temperature,
            extraAttributes: extraAttributes
        )
        currentRecords.append(point)
    }

    private mutating func decodeLap(
        _ fields: [UInt8: (FITFieldDefinition, Data)],
        bigEndian: Bool,
        timestamp: UInt32?
    ) {
        let startTime = decodeUInt32(fields[2], bigEndian: bigEndian).map(fitDate)

        var startCoord: TrackCoordinate?
        if let lat = decodeSInt32(fields[3], bigEndian: bigEndian),
           let lon = decodeSInt32(fields[4], bigEndian: bigEndian) {
            let c = TrackCoordinate(latitude: Double(lat) * FITParser.semicircleToDegrees, longitude: Double(lon) * FITParser.semicircleToDegrees)
            if c.isValid { startCoord = c }
        }

        var endCoord: TrackCoordinate?
        if let lat = decodeSInt32(fields[5], bigEndian: bigEndian),
           let lon = decodeSInt32(fields[6], bigEndian: bigEndian) {
            let c = TrackCoordinate(latitude: Double(lat) * FITParser.semicircleToDegrees, longitude: Double(lon) * FITParser.semicircleToDegrees)
            if c.isValid { endCoord = c }
        }

        let totalElapsedTime = decodeUInt32(fields[7], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let totalTimerTime = decodeUInt32(fields[8], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let totalDistance = decodeUInt32(fields[9], bigEndian: bigEndian).map { Double($0) / 100.0 }
        let totalCalories = decodeUInt16(fields[11], bigEndian: bigEndian).map(Int.init)

        let avgSpeed = decodeUInt32(fields[110], bigEndian: bigEndian).map { Double($0) / 1000.0 }
            ?? decodeUInt16(fields[13], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let maxSpeed = decodeUInt32(fields[111], bigEndian: bigEndian).map { Double($0) / 1000.0 }
            ?? decodeUInt16(fields[14], bigEndian: bigEndian).map { Double($0) / 1000.0 }

        let avgHR = decodeUInt8(fields[15]).map(Int.init)
        let maxHR = decodeUInt8(fields[16]).map(Int.init)
        let avgCadence = decodeUInt8(fields[17]).map(Int.init)
        let avgPower = decodeUInt16(fields[19], bigEndian: bigEndian).map(Int.init)
        let maxPower = decodeUInt16(fields[20], bigEndian: bigEndian).map(Int.init)
        let totalAscent = decodeUInt16(fields[21], bigEndian: bigEndian).map(Double.init)
        let totalDescent = decodeUInt16(fields[22], bigEndian: bigEndian).map(Double.init)

        laps.append(
            LapSummary(
                index: laps.count,
                startTime: startTime,
                timestamp: timestamp.map(fitDate),
                totalElapsedTime: totalElapsedTime,
                totalTimerTime: totalTimerTime,
                totalDistance: totalDistance,
                totalAscent: totalAscent,
                totalDescent: totalDescent,
                averageSpeed: avgSpeed,
                maxSpeed: maxSpeed,
                averageHeartRate: avgHR,
                maxHeartRate: maxHR,
                averageCadence: avgCadence,
                averagePower: avgPower,
                maxPower: maxPower,
                totalCalories: totalCalories,
                startCoordinate: startCoord,
                endCoordinate: endCoord
            )
        )
    }

    private mutating func decodeSession(
        _ fields: [UInt8: (FITFieldDefinition, Data)],
        bigEndian: Bool,
        timestamp: UInt32?
    ) {
        let startTime = decodeUInt32(fields[2], bigEndian: bigEndian).map(fitDate)
        let sport = decodeUInt8(fields[5]).map { FITLookupTables.sportName($0) }
        let subSport = decodeUInt8(fields[6]).map { FITLookupTables.subSportName($0) }

        if metadata.sport == nil, let sport { metadata.sport = sport }
        if metadata.subSport == nil, let subSport { metadata.subSport = subSport }
        if metadata.time == nil, let startTime { metadata.time = startTime }

        let totalElapsedTime = decodeUInt32(fields[7], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let totalTimerTime = decodeUInt32(fields[8], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let totalDistance = decodeUInt32(fields[9], bigEndian: bigEndian).map { Double($0) / 100.0 }
        let totalCalories = decodeUInt16(fields[11], bigEndian: bigEndian).map(Int.init)

        let avgSpeed = decodeUInt32(fields[124], bigEndian: bigEndian).map { Double($0) / 1000.0 }
            ?? decodeUInt16(fields[14], bigEndian: bigEndian).map { Double($0) / 1000.0 }
        let maxSpeed = decodeUInt32(fields[125], bigEndian: bigEndian).map { Double($0) / 1000.0 }
            ?? decodeUInt16(fields[15], bigEndian: bigEndian).map { Double($0) / 1000.0 }

        let avgHR = decodeUInt8(fields[16]).map(Int.init)
        let maxHR = decodeUInt8(fields[17]).map(Int.init)
        let avgCadence = decodeUInt8(fields[18]).map(Int.init)
        let avgPower = decodeUInt16(fields[20], bigEndian: bigEndian).map(Int.init)
        let maxPower = decodeUInt16(fields[21], bigEndian: bigEndian).map(Int.init)
        let totalAscent = decodeUInt16(fields[22], bigEndian: bigEndian).map(Double.init)
        let totalDescent = decodeUInt16(fields[23], bigEndian: bigEndian).map(Double.init)

        let minAlt = decodeUInt32(fields[127], bigEndian: bigEndian).map { Double($0) / 5.0 - 500.0 }
            ?? decodeUInt16(fields[71], bigEndian: bigEndian).map { Double($0) / 5.0 - 500.0 }
        let maxAlt = decodeUInt32(fields[128], bigEndian: bigEndian).map { Double($0) / 5.0 - 500.0 }
            ?? decodeUInt16(fields[50], bigEndian: bigEndian).map { Double($0) / 5.0 - 500.0 }

        sessions.append(
            SessionSummary(
                sport: sport,
                subSport: subSport,
                startTime: startTime,
                timestamp: timestamp.map(fitDate),
                totalElapsedTime: totalElapsedTime,
                totalTimerTime: totalTimerTime,
                totalDistance: totalDistance,
                totalAscent: totalAscent,
                totalDescent: totalDescent,
                averageSpeed: avgSpeed,
                maxSpeed: maxSpeed,
                averageHeartRate: avgHR,
                maxHeartRate: maxHR,
                averageCadence: avgCadence,
                averagePower: avgPower,
                maxPower: maxPower,
                totalCalories: totalCalories,
                minAltitude: minAlt,
                maxAltitude: maxAlt
            )
        )
    }

    private mutating func decodeDeveloperDataID(_ fields: [UInt8: (FITFieldDefinition, Data)], bigEndian: Bool) {
        guard let devIndex = decodeUInt8(fields[3]) else { return }
        let appID = fields[1]?.1
        let mfgID = decodeUInt16(fields[2], bigEndian: bigEndian)
        let appVersion = decodeUInt32(fields[4], bigEndian: bigEndian)
        preservation.developerDataIDs.append(
            FITDeveloperDataID(
                developerDataIndex: devIndex,
                applicationID: appID,
                manufacturerID: mfgID,
                applicationVersion: appVersion
            )
        )
    }

    private mutating func decodeFieldDescription(_ fields: [UInt8: (FITFieldDefinition, Data)], bigEndian: Bool) {
        guard let devIndex = decodeUInt8(fields[0]),
              let fieldDefNum = decodeUInt8(fields[1]),
              let baseTypeID = decodeUInt8(fields[2]) else {
            return
        }
        let fieldName = decodeString(fields[3])
        let scale = decodeUInt8(fields[6]).map(Double.init)
        let offset = decodeSInt8(fields[7]).map(Double.init)
        let units = decodeString(fields[8])
        let nativeMsgNum = decodeUInt16(fields[14], bigEndian: bigEndian)
        let nativeFieldNum = decodeUInt8(fields[15])

        let desc = FITFieldDescription(
            developerDataIndex: devIndex,
            fieldDefinitionNumber: fieldDefNum,
            fitBaseTypeID: baseTypeID,
            fieldName: fieldName,
            units: units,
            scale: scale,
            offset: offset,
            nativeMessageNumber: nativeMsgNum,
            nativeFieldNumber: nativeFieldNum
        )
        preservation.fieldDescriptions.append(desc)
        let key = (UInt16(devIndex) << 8) | UInt16(fieldDefNum)
        fieldDescriptionMap[key] = desc
    }

    // MARK: Primitive Binary Readers & FIT Invalid Sentinel Filtering

    private func fitDate(_ fitTimestamp: UInt32) -> Date {
        Date(timeIntervalSince1970: TimeInterval(fitTimestamp) + FITParser.fitEpochOffset)
    }

    private func readUInt16(at offset: Int, bigEndian: Bool) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1])
        return bigEndian ? ((b0 << 8) | b1) : ((b1 << 8) | b0)
    }

    private func readUInt32(at offset: Int, bigEndian: Bool) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1])
        let b2 = UInt32(data[offset + 2])
        let b3 = UInt32(data[offset + 3])
        return bigEndian
            ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            : ((b3 << 24) | (b2 << 16) | (b1 << 8) | b0)
    }

    private func decodeUInt8(_ entry: (FITFieldDefinition, Data)?) -> UInt8? {
        guard let (def, bytes) = entry, bytes.count >= 1 else { return nil }
        let val = bytes[bytes.startIndex]
        let baseNum = def.baseType & 0x1F
        if baseNum == 0x0A { // uint8z invalid = 0x00
            return val == 0x00 ? nil : val
        }
        return val == 0xFF ? nil : val
    }

    private func decodeSInt8(_ entry: (FITFieldDefinition, Data)?) -> Int8? {
        guard let (_, bytes) = entry, bytes.count >= 1 else { return nil }
        let val = Int8(bitPattern: bytes[bytes.startIndex])
        return val == 0x7F ? nil : val
    }

    private func decodeUInt16(_ entry: (FITFieldDefinition, Data)?, bigEndian: Bool) -> UInt16? {
        guard let (def, bytes) = entry, bytes.count >= 2 else { return nil }
        let b0 = UInt16(bytes[bytes.startIndex])
        let b1 = UInt16(bytes[bytes.startIndex + 1])
        let val = bigEndian ? ((b0 << 8) | b1) : ((b1 << 8) | b0)
        let baseNum = def.baseType & 0x1F
        if baseNum == 0x0B { // uint16z invalid = 0x0000
            return val == 0x0000 ? nil : val
        }
        return val == 0xFFFF ? nil : val
    }

    private func decodeSInt16(_ entry: (FITFieldDefinition, Data)?, bigEndian: Bool) -> Int16? {
        guard let (_, bytes) = entry, bytes.count >= 2 else { return nil }
        let b0 = UInt16(bytes[bytes.startIndex])
        let b1 = UInt16(bytes[bytes.startIndex + 1])
        let raw = bigEndian ? ((b0 << 8) | b1) : ((b1 << 8) | b0)
        let val = Int16(bitPattern: raw)
        return val == 0x7FFF ? nil : val
    }

    private func decodeUInt32(_ entry: (FITFieldDefinition, Data)?, bigEndian: Bool) -> UInt32? {
        guard let (def, bytes) = entry, bytes.count >= 4 else { return nil }
        let b0 = UInt32(bytes[bytes.startIndex])
        let b1 = UInt32(bytes[bytes.startIndex + 1])
        let b2 = UInt32(bytes[bytes.startIndex + 2])
        let b3 = UInt32(bytes[bytes.startIndex + 3])
        let val = bigEndian
            ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            : ((b3 << 24) | (b2 << 16) | (b1 << 8) | b0)
        let baseNum = def.baseType & 0x1F
        if baseNum == 0x0C { // uint32z invalid = 0x00000000
            return val == 0 ? nil : val
        }
        return val == 0xFFFF_FFFF ? nil : val
    }

    private func decodeSInt32(_ entry: (FITFieldDefinition, Data)?, bigEndian: Bool) -> Int32? {
        guard let (_, bytes) = entry, bytes.count >= 4 else { return nil }
        let b0 = UInt32(bytes[bytes.startIndex])
        let b1 = UInt32(bytes[bytes.startIndex + 1])
        let b2 = UInt32(bytes[bytes.startIndex + 2])
        let b3 = UInt32(bytes[bytes.startIndex + 3])
        let raw = bigEndian
            ? ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
            : ((b3 << 24) | (b2 << 16) | (b1 << 8) | b0)
        let val = Int32(bitPattern: raw)
        return val == 0x7FFF_FFFF ? nil : val
    }

    private func decodeString(_ entry: (FITFieldDefinition, Data)?) -> String? {
        guard let (_, bytes) = entry, !bytes.isEmpty else { return nil }
        let prefix = bytes.prefix { $0 != 0 }
        guard !prefix.isEmpty else { return nil }
        return String(data: Data(prefix), encoding: .utf8)
    }

    private func decodeDeveloperNumericValue(
        _ bytes: Data,
        description: FITFieldDescription,
        bigEndian: Bool
    ) -> Double? {
        let baseNum = description.fitBaseTypeID & 0x1F
        let dummyDef = FITFieldDefinition(fieldDefNum: 0, size: UInt8(min(bytes.count, 255)), baseType: description.fitBaseTypeID)
        let raw: Double?
        switch baseNum {
        case 0x01: raw = decodeSInt8((dummyDef, bytes)).map(Double.init)
        case 0x02, 0x0A: raw = decodeUInt8((dummyDef, bytes)).map(Double.init)
        case 0x03: raw = decodeSInt16((dummyDef, bytes), bigEndian: bigEndian).map(Double.init)
        case 0x04, 0x0B: raw = decodeUInt16((dummyDef, bytes), bigEndian: bigEndian).map(Double.init)
        case 0x05: raw = decodeSInt32((dummyDef, bytes), bigEndian: bigEndian).map(Double.init)
        case 0x06, 0x0C: raw = decodeUInt32((dummyDef, bytes), bigEndian: bigEndian).map(Double.init)
        case 0x08 where bytes.count >= 4:
            if let bits = decodeUInt32((dummyDef, bytes), bigEndian: bigEndian) {
                let f = Float32(bitPattern: bits)
                raw = f.isFinite ? Double(f) : nil
            } else {
                raw = nil
            }
        default:
            raw = nil
        }
        guard let value = raw else { return nil }
        let scale = (description.scale ?? 1.0) == 0 ? 1.0 : (description.scale ?? 1.0)
        let offset = description.offset ?? 0.0
        return value / scale - offset
    }
}

// MARK: - Garmin FIT Enum Lookup Tables

private enum FITLookupTables {
    static func sportName(_ id: UInt8) -> String {
        switch id {
        case 0: return "Generic"
        case 1: return "Running"
        case 2: return "Cycling"
        case 3: return "Transition"
        case 4: return "Fitness Equipment"
        case 5: return "Swimming"
        case 6: return "Basketball"
        case 7: return "Soccer"
        case 8: return "Tennis"
        case 10: return "Training"
        case 11: return "Walking"
        case 12: return "Cross Country Skiing"
        case 13: return "Alpine Skiing"
        case 14: return "Snowboarding"
        case 15: return "Rowing"
        case 16: return "Mountaineering"
        case 17: return "Hiking"
        case 18: return "Multisport"
        case 19: return "Paddling"
        case 21: return "E-Biking"
        case 37: return "Stand Up Paddleboarding"
        case 41: return "Kayaking"
        case 43: return "Sailing"
        default: return "Sport \(id)"
        }
    }

    static func subSportName(_ id: UInt8) -> String {
        switch id {
        case 0: return "Generic"
        case 1: return "Treadmill"
        case 2: return "Street"
        case 3: return "Trail"
        case 4: return "Track"
        case 5: return "Spin"
        case 6: return "Indoor Cycling"
        case 7: return "Road"
        case 8: return "Mountain"
        case 9: return "Downhill"
        case 10: return "Recumbent"
        case 11: return "Cyclocross"
        case 14: return "Indoor Rowing"
        case 17: return "Lap Swimming"
        case 18: return "Open Water"
        case 46: return "Gravel Cycling"
        case 58: return "Virtual Activity"
        default: return "SubSport \(id)"
        }
    }

    static func manufacturerName(_ id: UInt16) -> String {
        switch id {
        case 1: return "Garmin"
        case 15: return "Dynastream"
        case 23: return "Suunto"
        case 32: return "Wahoo Fitness"
        case 38: return "BKOOL"
        case 69: return "Stages Cycling"
        case 76: return "Moxy"
        case 89: return "Tacx"
        case 95: return "Stryd"
        case 123: return "Polar"
        case 255: return "Development"
        case 260: return "Zwift"
        case 263: return "Favero Electronics"
        case 265: return "Strava"
        case 267: return "Bryton"
        case 281: return "TrainerRoad"
        case 294: return "COROS"
        case 301: return "Hammerhead"
        default: return "Manufacturer \(id)"
        }
    }

    static func coursePointType(_ id: UInt8) -> String {
        switch id {
        case 0: return "Generic"
        case 1: return "Summit"
        case 2: return "Valley"
        case 3: return "Water"
        case 4: return "Food"
        case 5: return "Danger"
        case 6: return "Left"
        case 7: return "Right"
        case 8: return "Straight"
        case 9: return "First Aid"
        case 10: return "Category 4 Climb"
        case 11: return "Category 3 Climb"
        case 12: return "Category 2 Climb"
        case 13: return "Category 1 Climb"
        case 14: return "Hors Catégorie"
        case 15: return "Sprint"
        case 16: return "Left Fork"
        case 17: return "Right Fork"
        case 18: return "Middle Fork"
        case 19: return "Slight Left"
        case 20: return "Sharp Left"
        case 21: return "Slight Right"
        case 22: return "Sharp Right"
        case 23: return "U-Turn"
        default: return "Course Point"
        }
    }
}
