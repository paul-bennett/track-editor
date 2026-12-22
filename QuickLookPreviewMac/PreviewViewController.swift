//
//  PreviewViewController.swift
//  QuickLookPreviewMac
//

import Cocoa
import Quartz
import SwiftUI
import TrackCore

class PreviewViewController: NSViewController, QLPreviewingController {
    private var hostingController: NSHostingController<QuickLookPreviewView>?

    override var nibName: NSNib.Name? {
        NSNib.Name("PreviewViewController")
    }

    override func loadView() {
        super.loadView()
        preferredContentSize = CGSize(width: 860, height: 620)
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let model = try await Task.detached(priority: .userInitiated) {
            try TrackParser.parse(url: url)
        }.value

        await MainActor.run {
            mountPreview(for: model)
        }
    }

    @MainActor
    private func mountPreview(for model: TrackDocumentModel) {
        if let existing = hostingController {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            hostingController = nil
        }

        let host = NSHostingController(rootView: QuickLookPreviewView(document: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        hostingController = host
    }
}
