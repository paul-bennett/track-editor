//
//  TrackEditorApp.swift
//  Track Editor
//

import SwiftUI
import TrackCore
#if os(macOS)
import AppKit
#endif

@main
struct TrackEditorApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(TrackEditorAppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        DocumentGroup(newDocument: TrackFileDocument()) { file in
            ContentView(document: file.$document)
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 780)
        #endif
        .commands {
            TrackEditorCommands()
        }
    }
}

#if os(macOS)
final class TrackEditorAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            DefaultFileHandlerManager.shared.checkOnAppLaunch()
        }
    }
}
#endif

// MARK: - Focused Document Commands

struct EditModeCommandsActions {
    let canEdit: Bool
    let isEditing: Bool
    let toggleEditMode: () -> Void
    let canSplitAtCurrentPoint: Bool
    let splitAtCurrentPoint: () -> Void
    let combineFiles: () -> Void
}

private struct EditModeCommandsActionsKey: FocusedValueKey {
    typealias Value = EditModeCommandsActions
}

struct MetricCommandsActions {
    let availableMetrics: [TelemetryMetric]
    let selectedMetric: TelemetryMetric
    let selectMetric: (TelemetryMetric) -> Void
    let cycleMetric: (Int) -> Void
}

private struct MetricCommandsActionsKey: FocusedValueKey {
    typealias Value = MetricCommandsActions
}

extension FocusedValues {
    var editModeCommandsActions: EditModeCommandsActions? {
        get { self[EditModeCommandsActionsKey.self] }
        set { self[EditModeCommandsActionsKey.self] = newValue }
    }

    var metricCommandsActions: MetricCommandsActions? {
        get { self[MetricCommandsActionsKey.self] }
        set { self[MetricCommandsActionsKey.self] = newValue }
    }
}

struct TrackEditorCommands: Commands {
    @FocusedValue(\.editModeCommandsActions) private var editModeActions
    @FocusedValue(\.metricCommandsActions) private var metricActions

    private var canCycleMetrics: Bool {
        (metricActions?.availableMetrics.count ?? 0) >= 2
    }

    var body: some Commands {
        #if os(macOS)
        CommandGroup(after: .appInfo) {
            Divider()
            Button("Set as Default for GPX & FIT Files…") {
                DefaultFileHandlerManager.shared.promptIfNeeded(force: true)
            }
        }
        #endif

        CommandGroup(after: .newItem) {
            Divider()

            Button("Split File at Current Point…") {
                editModeActions?.splitAtCurrentPoint()
            }
            .disabled(!(editModeActions?.canSplitAtCurrentPoint ?? false))

            Button("Combine Files…") {
                editModeActions?.combineFiles()
            }
            .disabled(editModeActions == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()

            Button(editModeActions?.isEditing == true ? "Exit Edit Mode" : "Enter Edit Mode") {
                editModeActions?.toggleEditMode()
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!(editModeActions?.canEdit ?? false))
        }

        CommandGroup(after: .toolbar) {
            Divider()

            Button("Next Metric") {
                metricActions?.cycleMetric(1)
            }
            .keyboardShortcut("m", modifiers: [.control])
            .disabled(!canCycleMetrics)

            Button("Previous Metric") {
                metricActions?.cycleMetric(-1)
            }
            .keyboardShortcut("m", modifiers: [.control, .shift])
            .disabled(!canCycleMetrics)

            Menu("Telemetry Metric") {
                let metrics = metricActions?.availableMetrics ?? TelemetryMetric.allCases
                ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                    metricMenuItem(metric, shortcutDigit: index + 1)
                }
            }
            .disabled(metricActions == nil || (metricActions?.availableMetrics.isEmpty ?? true))
        }
    }

    @ViewBuilder
    private func metricMenuItem(_ metric: TelemetryMetric, shortcutDigit: Int) -> some View {
        let toggle = Toggle(
            metric.displayName,
            isOn: Binding(
                get: { metricActions?.selectedMetric == metric },
                set: { isOn in
                    if isOn {
                        metricActions?.selectMetric(metric)
                    }
                }
            )
        )
        .disabled(metricActions == nil)

        if let digitChar = String(shortcutDigit).first, (1...6).contains(shortcutDigit) {
            toggle.keyboardShortcut(KeyEquivalent(digitChar), modifiers: .command)
        } else {
            toggle
        }
    }
}
