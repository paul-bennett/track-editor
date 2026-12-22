//
//  DefaultFileHandlerManager.swift
//  Track Editor
//

#if os(macOS)
import AppKit
import Foundation
import TrackCore
import UniformTypeIdentifiers

@MainActor
final class DefaultFileHandlerManager {
    static let shared = DefaultFileHandlerManager()

    private static let suppressPromptDefaultsKey = "TrackEditor.SuppressDefaultAppPrompt"

    private struct FileTypeRequirement {
        let format: TrackFileFormat
        let displayName: String
        let roleDescription: String
        let contentTypes: [UTType]
    }

    private var hasCheckedOnLaunch = false
    private var isPrompting = false
    private var modalObserver: NSObjectProtocol?

    private init() {}

    /// Runs a one-time startup check to see if Track Editor is registered as the default app
    /// for GPX and Garmin FIT files, offering to register it if not.
    func checkOnAppLaunch() {
        guard !hasCheckedOnLaunch, !isAutomatedOrPreviewEnvironment else { return }
        hasCheckedOnLaunch = true

        guard !UserDefaults.standard.bool(forKey: Self.suppressPromptDefaultsKey) else { return }
        guard !unregisteredRequirements().isEmpty else { return }

        Task { @MainActor [weak self] in
            // Allow the app and initial window / Open panel to finish settling
            try? await Task.sleep(for: .milliseconds(450))
            self?.presentLaunchPromptWhenReady()
        }
    }

    /// Checks current file-type associations and prompts the user to register Track Editor.
    /// When `force` is `true` (e.g., invoked from the menu bar), ignores the "Don't ask again"
    /// preference and confirms if Track Editor is already the default app.
    func promptIfNeeded(force: Bool) {
        guard !isPrompting, !isAutomatedOrPreviewEnvironment else { return }

        let missing = unregisteredRequirements()
        if missing.isEmpty {
            if force {
                isPrompting = true
                defer { isPrompting = false }

                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = "Track Editor Is Already the Default App"
                alert.informativeText = "Track Editor is currently registered as the default editor for GPX (.gpx) files and viewer for Garmin FIT (.fit) files."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
            return
        }

        if !force && UserDefaults.standard.bool(forKey: Self.suppressPromptDefaultsKey) {
            return
        }

        isPrompting = true

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Make Track Editor the Default App?"
        alert.informativeText = promptMessage(for: missing)
        alert.addButton(withTitle: "Set as Default")
        alert.addButton(withTitle: "Not Now")

        if !force {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't ask again"
        }

        let response = alert.runModal()

        if !force, alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: Self.suppressPromptDefaultsKey)
        }

        if response == .alertFirstButtonReturn {
            Task { @MainActor [weak self] in
                await self?.registerAsDefault(for: missing)
                self?.isPrompting = false
            }
        } else {
            isPrompting = false
        }
    }

    // MARK: - Private Helpers

    private var isAutomatedOrPreviewEnvironment: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCODE_RUNNING_FOR_PREVIEWS"] != nil
            || env["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    private func presentLaunchPromptWhenReady() {
        // Avoid colliding with the macOS DocumentGroup startup Open panel
        if let modalWindow = NSApp.modalWindow {
            if modalObserver == nil {
                modalObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: modalWindow,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        if let observer = self?.modalObserver {
                            NotificationCenter.default.removeObserver(observer)
                            self?.modalObserver = nil
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                        self?.presentLaunchPromptWhenReady()
                    }
                }
            }
            return
        }

        promptIfNeeded(force: false)
    }

    private func allRequirements() -> [FileTypeRequirement] {
        [
            FileTypeRequirement(
                format: .gpx,
                displayName: "GPX (.gpx)",
                roleDescription: "editor",
                contentTypes: resolvedContentTypes(primary: .gpx, filenameExtension: "gpx")
            ),
            FileTypeRequirement(
                format: .fit,
                displayName: "Garmin FIT (.fit)",
                roleDescription: "viewer",
                contentTypes: resolvedContentTypes(primary: .fit, filenameExtension: "fit")
            )
        ]
    }

    private func resolvedContentTypes(primary: UTType, filenameExtension: String) -> [UTType] {
        var types: [UTType] = [primary]
        if let extType = UTType(filenameExtension: filenameExtension),
           !extType.isDynamic,
           !types.contains(extType) {
            types.append(extType)
        }
        return types
    }

    private func unregisteredRequirements() -> [FileTypeRequirement] {
        allRequirements().filter { requirement in
            requirement.contentTypes.contains { !isCurrentAppDefault(for: $0) }
        }
    }

    private func isCurrentAppDefault(for contentType: UTType) -> Bool {
        guard let handlerURL = NSWorkspace.shared.urlForApplication(toOpen: contentType) else {
            return false
        }
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        if handlerURL.standardizedFileURL == currentAppURL {
            return true
        }
        if let currentBundleID = Bundle.main.bundleIdentifier,
           let handlerBundleID = Bundle(url: handlerURL)?.bundleIdentifier,
           handlerBundleID == currentBundleID {
            return true
        }
        return false
    }

    private func promptMessage(for missing: [FileTypeRequirement]) -> String {
        if missing.count == 1, let req = missing.first {
            return "Track Editor is not currently set as the default \(req.roleDescription) for \(req.displayName) files. Would you like to set it as the default app for \(req.displayName) files?"
        }
        return "Track Editor is not currently set as the default app for GPX (.gpx) and Garmin FIT (.fit) files. Would you like to set it as the default editor for GPX files and viewer for FIT files?"
    }

    private func registerAsDefault(for requirements: [FileTypeRequirement]) async {
        let appURL = Bundle.main.bundleURL
        var failedNames: [String] = []
        var firstError: Error?

        for requirement in requirements {
            for contentType in requirement.contentTypes {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType)
                } catch {
                    let nsError = error as NSError
                    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                        continue
                    }
                    if !failedNames.contains(requirement.displayName) {
                        failedNames.append(requirement.displayName)
                    }
                    if firstError == nil {
                        firstError = error
                    }
                }
            }
        }

        if !failedNames.isEmpty {
            let errorAlert = NSAlert()
            errorAlert.alertStyle = .warning
            errorAlert.messageText = "Could Not Update Default App"
            let joined = failedNames.joined(separator: " and ")
            let detail = firstError?.localizedDescription ?? "An unknown error occurred."
            errorAlert.informativeText = "Track Editor could not be set as the default app for \(joined). You can also set this in Finder using Get Info → Open with → Change All.\n\n\(detail)"
            errorAlert.addButton(withTitle: "OK")
            errorAlert.runModal()
        }
    }
}
#endif
