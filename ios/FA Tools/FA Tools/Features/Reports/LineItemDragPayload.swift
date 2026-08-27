//
//  LineItemDragPayload.swift
//  FA Tools
//
//  The Transferable payload carried by a line-item drag on the report detail
//  page. It intentionally carries only the item's `id`: the drop handler looks
//  the item up inside the report it is already showing, so a drag can never
//  smuggle in an item from another report (or a stray text drop from another
//  app) - anything that doesn't resolve to an item on this report is rejected.
//
//  `.json` is used as the content type rather than a custom exported UTType so
//  no Info.plist type declaration is needed; a foreign JSON drop simply fails
//  to decode into this shape and is rejected the same way.
//

import CoreTransferable
import Foundation
import UniformTypeIdentifiers

struct LineItemDragPayload: Codable, Transferable {
    let itemID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}
