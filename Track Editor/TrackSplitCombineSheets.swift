//
//  TrackSplitCombineSheets.swift
//  Track Editor
//

import SwiftUI
import TrackCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// MARK: - Split File Sheet

struct SplitTrackSheet: View {
    enum SplitOutputMode: String, CaseIterable, Identifiable {
        case saveBothNewFiles
        case trimCurrentAndSaveSecond

        var id: String { rawValue }

        var title: String {
            switch self {
            case .saveBothNewFiles:
                return "Save Two New GPX Files"
            case .trimCurrentAndSaveSecond:
                return "Trim Current File & Save Part 2"
            }
        }

        var subtitle: String {
            switch self {
            case .saveBothNewFiles:
                return "Saves Part 1 and Part 2 as new files and leaves the original untouched."
            case .trimCurrentAndSaveSecond:
                return "Trims this document to Part 1 (undoable) and saves Part 2 as a new file."
            }
        }
    }

    let model: TrackDocumentModel
    let target: EditableSeriesTarget
    let splitIndex: Int
    let canTrimCurrentDocument: Bool
    let unitPreference: UnitPreference
    let onTrimCurrentToFirst: (TrackDocumentModel) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var splitResult: TrackSplitResult?
    @State private var outputMode: SplitOutputMode = .saveBothNewFiles
    @State private var part1FileName: String = ""
    @State private var part2FileName: String = ""
    @State private var openSavedFiles: Bool = true
    @State private var errorMessage: String?

    // Cross-platform fileExporter state (used on iOS / visionOS)
    @State private var exportDocument: GPXExportDocument?
    @State private var exportDefaultName: String = ""
    @State private var showFileExporter: Bool = false
    @State private var pendingExportStep: PendingExportStep?

    private enum PendingExportStep {
        case part1ThenPart2
        case part2Only(trimCurrentAfterSave: Bool)
    }

    init(
        model: TrackDocumentModel,
        target: EditableSeriesTarget,
        splitIndex: Int,
        canTrimCurrentDocument: Bool,
        unitPreference: UnitPreference,
        onTrimCurrentToFirst: @escaping (TrackDocumentModel) -> Void
    ) {
        self.model = model
        self.target = target
        self.splitIndex = splitIndex
        self.canTrimCurrentDocument = canTrimCurrentDocument
        self.unitPreference = unitPreference
        self.onTrimCurrentToFirst = onTrimCurrentToFirst

        let computed = TrackEditorEngine.splitDocument(model, target: target, at: splitIndex)
        _splitResult = State(initialValue: computed)
        _part1FileName = State(initialValue: computed?.first.fileName ?? "Track - Part 1.gpx")
        _part2FileName = State(initialValue: computed?.second.fileName ?? "Track - Part 2.gpx")
    }

    private var splitPointEntry: EditablePointEntry? {
        let entries = TrackEditorEngine.points(in: model, target: target)
        guard entries.indices.contains(splitIndex) else { return nil }
        return entries[splitIndex]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            if let result = splitResult {
                summaryCards(result)

                if canTrimCurrentDocument {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Output Behavior")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Picker("Output Behavior", selection: $outputMode) {
                            ForEach(SplitOutputMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(outputMode.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    if outputMode == .saveBothNewFiles || !canTrimCurrentDocument {
                        LabeledContent("Part 1 Filename") {
                            TextField("Part 1.gpx", text: $part1FileName)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    LabeledContent("Part 2 Filename") {
                        TextField("Part 2.gpx", text: $part2FileName)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                #if os(macOS)
                Toggle("Open saved file\(outputMode == .saveBothNewFiles || !canTrimCurrentDocument ? "s" : "") after splitting", isOn: $openSavedFiles)
                    .font(.callout)
                #endif
            } else {
                ContentUnavailableView(
                    "Cannot Split Here",
                    systemImage: "scissors",
                    description: Text("Move the playhead to an interior point (not the very first or last point) to split the file into two tracks.")
                )
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if let result = splitResult {
                    Button {
                        performSplit(result)
                    } label: {
                        Label(
                            effectiveMode == .saveBothNewFiles ? "Choose Folder & Save Both…" : "Save Part 2 & Trim…",
                            systemImage: "arrow.triangle.branch"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(sanitizedFileName(part2FileName, fallback: "Part 2.gpx").isEmpty)
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 520)
        #else
        .frame(minWidth: 340, maxWidth: 520)
        #endif
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: .gpx,
            defaultFilename: exportDefaultName
        ) { exportResult in
            handleFileExporterCompletion(exportResult)
        }
    }

    private var effectiveMode: SplitOutputMode {
        canTrimCurrentDocument ? outputMode : .saveBothNewFiles
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Split File at Point #\(splitIndex + 1)", systemImage: "arrow.triangle.branch")
                .font(.headline)

            if let entry = splitPointEntry {
                let distanceText = TrackFormatter.distance(entry.cumulativeDistanceMeters, units: unitPreference)
                let timeText = entry.point.timestamp.map { " · \($0.formatted(date: .omitted, time: .standard))" } ?? ""
                Text("Part 1 ends with point #\(splitIndex + 1) and Part 2 starts with the exact same point (\(distanceText)\(timeText)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func summaryCards(_ result: TrackSplitResult) -> some View {
        let stats1 = TrackAnalytics.statistics(for: result.first)
        let stats2 = TrackAnalytics.statistics(for: result.second)
        return HStack(spacing: 10) {
            splitHalfCard(
                title: "Part 1",
                detail: "Points 1–\(splitIndex + 1)",
                stats: stats1,
                accent: .teal
            )
            splitHalfCard(
                title: "Part 2",
                detail: "Points \(splitIndex + 1)–\(TrackEditorEngine.points(in: model, target: target).count)",
                stats: stats2,
                accent: .indigo
            )
        }
    }

    private func splitHalfCard(
        title: String,
        detail: String,
        stats: TrackStatistics,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                Spacer()
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Text("\(stats.pointCount.formatted()) pts")
                    .font(.caption.weight(.medium).monospacedDigit())
                if let dist = stats.totalDistance {
                    Text("· \(TrackFormatter.distance(dist, units: unitPreference))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let dur = stats.elapsedDuration, dur > 0 {
                    Text("· \(TrackFormatter.duration(dur))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(accent.opacity(0.25), lineWidth: 1)
        )
    }

    private func sanitizedFileName(_ raw: String, fallback: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = fallback }
        // Strip path separators so filenames remain safe within the chosen directory
        trimmed = trimmed.replacingOccurrences(of: "/", with: "-")
        if !trimmed.lowercased().hasSuffix(".gpx") {
            trimmed += ".gpx"
        }
        return trimmed
    }

    private func performSplit(_ result: TrackSplitResult) {
        errorMessage = nil
        let name1 = sanitizedFileName(part1FileName, fallback: "Track - Part 1.gpx")
        let name2 = sanitizedFileName(part2FileName, fallback: "Track - Part 2.gpx")

        #if os(macOS)
        switch effectiveMode {
        case .saveBothNewFiles:
            let panel = NSOpenPanel()
            panel.title = "Choose Folder for Split GPX Files"
            panel.message = "Both \"\(name1)\" and \"\(name2)\" will be saved in this folder."
            panel.prompt = "Save Split Files"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false

            guard panel.runModal() == .OK, let folderURL = panel.url else { return }

            let url1 = folderURL.appendingPathComponent(name1)
            let url2 = folderURL.appendingPathComponent(name2)

            if url1.standardizedFileURL == url2.standardizedFileURL {
                errorMessage = "Part 1 and Part 2 must have different filenames."
                return
            }

            let existing = [url1, url2].filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                let confirm = NSAlert()
                confirm.alertStyle = .warning
                confirm.messageText = "Replace Existing File\(existing.count > 1 ? "s" : "")?"
                let names = existing.map(\.lastPathComponent).joined(separator: " and ")
                confirm.informativeText = "\(names) already exist\(existing.count > 1 ? "" : "s") in this folder. Replacing will overwrite the existing content."
                confirm.addButton(withTitle: "Replace")
                confirm.addButton(withTitle: "Cancel")
                guard confirm.runModal() == .alertFirstButtonReturn else { return }
            }

            do {
                try GPXWriter.serialize(result.first).write(to: url1, options: .atomic)
                try GPXWriter.serialize(result.second).write(to: url2, options: .atomic)
                if openSavedFiles {
                    NSDocumentController.shared.openDocument(withContentsOf: url1, display: true) { _, _, _ in }
                    NSDocumentController.shared.openDocument(withContentsOf: url2, display: true) { _, _, _ in }
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }

        case .trimCurrentAndSaveSecond:
            let panel = NSSavePanel()
            panel.title = "Save Part 2 GPX File"
            panel.prompt = "Save Part 2"
            panel.nameFieldStringValue = name2
            panel.allowedContentTypes = [.gpx]
            panel.canCreateDirectories = true

            guard panel.runModal() == .OK, let url2 = panel.url else { return }

            do {
                try GPXWriter.serialize(result.second).write(to: url2, options: .atomic)
                onTrimCurrentToFirst(result.first)
                if openSavedFiles {
                    NSDocumentController.shared.openDocument(withContentsOf: url2, display: true) { _, _, _ in }
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        #else
        switch effectiveMode {
        case .saveBothNewFiles:
            exportDocument = GPXExportDocument(model: result.first)
            exportDefaultName = name1
            pendingExportStep = .part1ThenPart2
            showFileExporter = true

        case .trimCurrentAndSaveSecond:
            exportDocument = GPXExportDocument(model: result.second)
            exportDefaultName = name2
            pendingExportStep = .part2Only(trimCurrentAfterSave: true)
            showFileExporter = true
        }
        #endif
    }

    private func handleFileExporterCompletion(_ exportResult: Result<URL, Error>) {
        guard let step = pendingExportStep else { return }
        pendingExportStep = nil

        switch exportResult {
        case .failure(let error):
            errorMessage = error.localizedDescription

        case .success:
            switch step {
            case .part1ThenPart2:
                guard let result = splitResult else {
                    dismiss()
                    return
                }
                let name2 = sanitizedFileName(part2FileName, fallback: "Track - Part 2.gpx")
                exportDocument = GPXExportDocument(model: result.second)
                exportDefaultName = name2
                pendingExportStep = .part2Only(trimCurrentAfterSave: false)
                showFileExporter = true

            case .part2Only(let trimCurrentAfterSave):
                if trimCurrentAfterSave, let result = splitResult {
                    onTrimCurrentToFirst(result.first)
                }
                dismiss()
            }
        }
    }
}

// MARK: - Combine Files Sheet

struct CombineTracksSheet: View {
    struct CombineItem: Identifiable {
        let id = UUID()
        let model: TrackDocumentModel
        let displayName: String
        let isCurrentDocument: Bool
        let earliestTime: Date?
        let pointCount: Int
        let totalDistance: Double?

        init(model: TrackDocumentModel, isCurrentDocument: Bool) {
            self.model = model
            self.displayName = model.fileName ?? model.displayTitle
            self.isCurrentDocument = isCurrentDocument
            self.earliestTime = TrackEditorEngine.earliestTimestamp(in: model)
            let stats = TrackAnalytics.statistics(for: model)
            self.pointCount = stats.pointCount
            self.totalDistance = stats.totalDistance
        }
    }

    let currentModel: TrackDocumentModel
    let canUpdateCurrentDocument: Bool
    let unitPreference: UnitPreference
    let onApplyToCurrentDocument: (TrackDocumentModel) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var items: [CombineItem]
    @State private var joinMode: CombineTrackMode = .separateTracks
    @State private var combinedName: String
    @State private var openExportedFile: Bool = true
    @State private var showFileImporter: Bool = false
    @State private var errorMessage: String?

    // Cross-platform fileExporter state (used on iOS / visionOS)
    @State private var exportDocument: GPXExportDocument?
    @State private var showFileExporter: Bool = false

    init(
        currentModel: TrackDocumentModel,
        canUpdateCurrentDocument: Bool,
        unitPreference: UnitPreference,
        preloadedModels: [TrackDocumentModel] = [],
        preloadedPosition: TrackInsertPosition = .end,
        onApplyToCurrentDocument: @escaping (TrackDocumentModel) -> Void
    ) {
        self.currentModel = currentModel
        self.canUpdateCurrentDocument = canUpdateCurrentDocument
        self.unitPreference = unitPreference
        self.onApplyToCurrentDocument = onApplyToCurrentDocument
        let currentItem = CombineItem(model: currentModel, isCurrentDocument: true)
        let extraItems = preloadedModels.map { CombineItem(model: $0, isCurrentDocument: false) }
        let initialItems: [CombineItem]
        switch preloadedPosition {
        case .start:
            initialItems = extraItems + [currentItem]
        case .end:
            initialItems = [currentItem] + extraItems
        @unknown default:
            initialItems = [currentItem] + extraItems
        }
        _items = State(initialValue: initialItems)
        _combinedName = State(initialValue: "\(currentModel.displayTitle) (Combined)")
    }

    private var canSortByTime: Bool {
        items.count >= 2 && items.filter({ $0.earliestTime != nil }).count >= 2
    }

    private var totalPoints: Int {
        items.reduce(0) { $0 + $1.pointCount }
    }

    private var totalDistance: Double {
        items.reduce(0.0) { $0 + ($1.totalDistance ?? 0.0) }
    }

    private var exportDefaultFileName: String {
        let cleaned = combinedName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let base = cleaned.isEmpty ? "Combined Track" : cleaned
        return base.lowercased().hasSuffix(".gpx") ? base : "\(base).gpx"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Combine Track Files", systemImage: "plus.rectangle.on.rectangle")
                        .font(.headline)
                    Text("Add one or more GPX or FIT files, arrange their order, and combine them into a single GPX track file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Add GPX / FIT Files…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    sortItemsByTime()
                } label: {
                    Label("Sort by Time", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canSortByTime)

                Spacer()

                Text("\(items.count) \(items.count == 1 ? "file" : "files") · \(totalPoints.formatted()) pts · \(TrackFormatter.distance(totalDistance, units: unitPreference))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            // Ordered file list
            List {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .frame(width: 22, height: 22)
                            .background(Color.accentColor.opacity(0.16), in: Circle())
                            .foregroundStyle(Color.accentColor)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)

                                if item.isCurrentDocument {
                                    Text("Current")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }

                                Text(item.model.format == .gpx ? "GPX" : "FIT")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }

                            HStack(spacing: 6) {
                                Text("\(item.pointCount.formatted()) pts")
                                if let dist = item.totalDistance {
                                    Text("· \(TrackFormatter.distance(dist, units: unitPreference))")
                                }
                                if let time = item.earliestTime {
                                    Text("· \(time.formatted(date: .abbreviated, time: .shortened))")
                                }
                            }
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 6)

                        HStack(spacing: 2) {
                            Button {
                                moveItem(at: index, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            .help("Move Up")

                            Button {
                                moveItem(at: index, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.borderless)
                            .disabled(index == items.count - 1)
                            .help("Move Down")

                            Button {
                                items.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .disabled(items.count <= 1)
                            .help("Remove from Combine List")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            #if os(macOS)
            .listStyle(.bordered)
            #else
            .listStyle(.insetGrouped)
            #endif
            .frame(minHeight: 150, maxHeight: 220)

            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Combined Name") {
                    TextField("Combined Track", text: $combinedName)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Track Joining")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Picker("Track Joining", selection: $joinMode) {
                        ForEach(CombineTrackMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(joinMode.detailDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                #if os(macOS)
                Toggle("Open exported file in Track Editor", isOn: $openExportedFile)
                    .font(.callout)
                #endif
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack(spacing: 8) {
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    exportCombinedFile()
                } label: {
                    Label("Export Combined GPX…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .disabled(items.count < 2)

                if canUpdateCurrentDocument {
                    Button {
                        applyToCurrentDocument()
                    } label: {
                        Label("Update Current Document", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(items.count < 2)
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 580)
        #else
        .frame(minWidth: 360, maxWidth: 580)
        #endif
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: UTType.supportedTrackTypes,
            allowsMultipleSelection: true
        ) { result in
            handleImportedFiles(result)
        }
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument,
            contentType: .gpx,
            defaultFilename: exportDefaultFileName
        ) { result in
            if case .failure(let error) = result {
                errorMessage = error.localizedDescription
            } else {
                dismiss()
            }
            exportDocument = nil
        }
    }

    private func moveItem(at index: Int, by delta: Int) {
        let dest = index + delta
        guard items.indices.contains(index), items.indices.contains(dest) else { return }
        items.swapAt(index, dest)
    }

    private func sortItemsByTime() {
        items.sort { lhs, rhs in
            switch (lhs.earliestTime, rhs.earliestTime) {
            case (let l?, let r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription

        case .success(let urls):
            var failures: [String] = []
            for url in urls {
                do {
                    let parsed = try TrackParser.parse(url: url)
                    items.append(CombineItem(model: parsed, isCurrentDocument: false))
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !failures.isEmpty {
                errorMessage = failures.joined(separator: "\n")
            }
        }
    }

    private func buildCombinedModel() -> TrackDocumentModel? {
        TrackEditorEngine.combineDocuments(
            items.map(\.model),
            mode: joinMode,
            name: combinedName
        )
    }

    private func applyToCurrentDocument() {
        errorMessage = nil
        guard let combined = buildCombinedModel() else {
            errorMessage = "Add at least one more file to combine."
            return
        }
        onApplyToCurrentDocument(combined)
        dismiss()
    }

    private func exportCombinedFile() {
        errorMessage = nil
        guard let combined = buildCombinedModel() else {
            errorMessage = "Add at least one more file to combine."
            return
        }

        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = "Export Combined GPX File"
        panel.prompt = "Export"
        panel.nameFieldStringValue = exportDefaultFileName
        panel.allowedContentTypes = [.gpx]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try GPXWriter.serialize(combined).write(to: url, options: .atomic)
            if openExportedFile {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        #else
        exportDocument = GPXExportDocument(model: combined)
        showFileExporter = true
        #endif
    }
}
// MARK: - Timeline Drag-and-Drop (Insert at Start / Append to End)

extension View {
    /// Allows dragging and dropping `.gpx` or `.fit` files onto the left half
    /// (insert at start) or right half (append to end) of a timeline or telemetry view.
    func timelineFileDrop(
        onDropModels: (([TrackDocumentModel], TrackInsertPosition) -> Void)?,
        onDropError: ((String) -> Void)? = nil
    ) -> some View {
        modifier(
            TimelineFileDropModifier(
                onDropModels: onDropModels,
                onDropError: onDropError
            )
        )
    }
}

private struct TimelineFileDropModifier: ViewModifier {
    let onDropModels: (([TrackDocumentModel], TrackInsertPosition) -> Void)?
    let onDropError: ((String) -> Void)?

    @State private var hoverPosition: TrackInsertPosition?
    @State private var viewWidth: CGFloat = 0

    func body(content: Content) -> some View {
        if let onDropModels {
            content
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { viewWidth = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, newWidth in
                                viewWidth = newWidth
                            }
                    }
                }
                .overlay {
                    if let hoverPosition {
                        TimelineDropOverlay(position: hoverPosition)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.14), value: hoverPosition)
                .onDrop(
                    of: [.fileURL, .gpx, .fit],
                    delegate: TimelineFileDropDelegate(
                        width: viewWidth,
                        hoverPosition: $hoverPosition,
                        onDropModels: onDropModels,
                        onDropError: onDropError
                    )
                )
        } else {
            content
        }
    }
}

private struct TimelineDropOverlay: View {
    let position: TrackInsertPosition

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                zoneHalf(
                    isActive: position == .start,
                    title: "Insert at Start",
                    systemImage: "arrow.left.to.line",
                    edgeAlignment: .leading
                )

                Rectangle()
                    .fill(Color.accentColor.opacity(0.35))
                    .frame(width: 1)
                    .padding(.vertical, 8)

                zoneHalf(
                    isActive: position == .end,
                    title: "Append to End",
                    systemImage: "arrow.right.to.line",
                    edgeAlignment: .trailing
                )
            }
            .background(.ultraThinMaterial.opacity(0.45))

            Rectangle()
                .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 2)
        }
    }

    private func zoneHalf(
        isActive: Bool,
        title: String,
        systemImage: String,
        edgeAlignment: Alignment
    ) -> some View {
        ZStack(alignment: edgeAlignment) {
            (isActive ? Color.accentColor.opacity(0.18) : Color.clear)

            if isActive {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 4)
            }

            Label(title, systemImage: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(isActive ? Color.white : Color.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    isActive
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(.regularMaterial),
                    in: Capsule()
                )
                .shadow(color: .black.opacity(isActive ? 0.18 : 0.05), radius: 6, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private struct TimelineFileDropDelegate: DropDelegate {
    let width: CGFloat
    @Binding var hoverPosition: TrackInsertPosition?
    let onDropModels: ([TrackDocumentModel], TrackInsertPosition) -> Void
    let onDropError: ((String) -> Void)?

    private func dropPosition(for info: DropInfo) -> TrackInsertPosition {
        let midX = width > 0 ? width / 2 : 200
        return info.location.x < midX ? .start : .end
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL, .gpx, .fit])
    }

    func dropEntered(info: DropInfo) {
        hoverPosition = dropPosition(for: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        hoverPosition = dropPosition(for: info)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        hoverPosition = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let targetPosition = dropPosition(for: info)
        hoverPosition = nil

        let providers = info.itemProviders(for: [.fileURL, .gpx, .fit])
        guard !providers.isEmpty else { return false }

        let onDropModels = self.onDropModels
        let onDropError = self.onDropError

        Task { @MainActor in
            var parsedModels: [TrackDocumentModel] = []
            var failureMessages: [String] = []

            for provider in providers {
                let result = await loadDroppedTrackModel(from: provider)
                switch result {
                case .success(let model):
                    parsedModels.append(model)
                case .failure(let error):
                    failureMessages.append(error.localizedDescription)
                }
            }

            if !parsedModels.isEmpty {
                onDropModels(parsedModels, targetPosition)
            }
            if !failureMessages.isEmpty {
                onDropError?(failureMessages.joined(separator: "\n"))
            }
        }

        return true
    }

    private func loadDroppedTrackModel(from provider: NSItemProvider) async -> Result<TrackDocumentModel, Error> {
        if provider.canLoadObject(ofClass: URL.self) {
            let urlResult: Result<TrackDocumentModel, Error> = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, error in
                    if let error {
                        continuation.resume(returning: .failure(error))
                        return
                    }
                    guard let url else {
                        continuation.resume(
                            returning: .failure(
                                TrackParseError.unsupportedFormat("Dropped item is not a readable track file.")
                            )
                        )
                        return
                    }
                    do {
                        let parsed = try TrackParser.parse(url: url)
                        continuation.resume(returning: .success(parsed))
                    } catch {
                        continuation.resume(returning: .failure(error))
                    }
                }
            }
            if case .success = urlResult {
                return urlResult
            }
            // Fall through if the provider also exposes raw GPX/FIT data (e.g. sandboxed Files drags)
            if !provider.hasItemConformingToTypeIdentifier(UTType.gpx.identifier)
                && !provider.hasItemConformingToTypeIdentifier(UTType.fit.identifier) {
                return urlResult
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let fileURLResult: Result<TrackDocumentModel, Error> = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                    if let error {
                        continuation.resume(returning: .failure(error))
                        return
                    }
                    guard let data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else {
                        continuation.resume(
                            returning: .failure(
                                TrackParseError.unsupportedFormat("Dropped item is not a readable track file.")
                            )
                        )
                        return
                    }
                    do {
                        let parsed = try TrackParser.parse(url: url)
                        continuation.resume(returning: .success(parsed))
                    } catch {
                        continuation.resume(returning: .failure(error))
                    }
                }
            }
            if case .success = fileURLResult {
                return fileURLResult
            }
            if !provider.hasItemConformingToTypeIdentifier(UTType.gpx.identifier)
                && !provider.hasItemConformingToTypeIdentifier(UTType.fit.identifier) {
                return fileURLResult
            }
        }

        let candidateTypes: [UTType] = [.gpx, .fit]
        for type in candidateTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let suggestedName = provider.suggestedName
            return await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    if let error {
                        continuation.resume(returning: .failure(error))
                        return
                    }
                    guard let data else {
                        continuation.resume(returning: .failure(TrackParseError.emptyFile))
                        return
                    }
                    do {
                        let parsed = try TrackParser.parse(
                            data: data,
                            fileName: suggestedName,
                            contentType: type
                        )
                        continuation.resume(returning: .success(parsed))
                    } catch {
                        continuation.resume(returning: .failure(error))
                    }
                }
            }
        }

        return .failure(TrackParseError.unsupportedFormat("Only GPX and FIT track files can be dropped here."))
    }
}

