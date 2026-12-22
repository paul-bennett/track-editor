//
//  ThumbnailProvider.swift
//  QuickLookThumbnailVisionOS
//

import CoreGraphics
import Foundation
import QuickLookThumbnailing
import TrackCore

class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        do {
            let document = try TrackParser.parse(url: request.fileURL)
            let size = request.maximumSize
            let reply = QLThumbnailReply(contextSize: size) { context -> Bool in
                let style = OfflineRouteRenderer.Style(
                    darkAppearance: false,
                    showGrid: true,
                    showStartFinish: true,
                    paddingFraction: 0.14
                )
                OfflineRouteRenderer.draw(document: document, in: context, size: size, style: style)
                return true
            }
            handler(reply, nil)
        } catch {
            handler(nil, error)
        }
    }
}
