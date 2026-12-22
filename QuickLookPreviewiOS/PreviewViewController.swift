//
//  PreviewViewController.swift
//  QuickLookPreviewiOS
//

import QuickLook
import SwiftUI
import TrackCore
import UIKit

class PreviewViewController: UIViewController, QLPreviewingController {
    private var hostingController: UIHostingController<QuickLookPreviewView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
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
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            hostingController = nil
        }

        let host = UIHostingController(rootView: QuickLookPreviewView(document: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        host.didMove(toParent: self)
        hostingController = host
    }
}
