//
//  TrackEditorApp.swift
//  Track Editor
//

import SwiftUI
import TrackCore

@main
struct TrackEditorApp: App {
    var body: some Scene {
        DocumentGroup(viewing: TrackFileDocument.self) { file in
            ContentView(document: file.document)
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 780)
        #endif
    }
}
