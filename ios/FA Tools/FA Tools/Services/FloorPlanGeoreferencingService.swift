//
//  FloorPlanGeoreferencingService.swift
//  FA Tools
//
//  Pure math converting between GPS coordinates and pixel coordinates on a
//  calibrated ProjectFloorPlan's rendered image. Equirectangular ("flat
//  earth") approximation - entirely adequate at single-building scale, and
//  consistent with the philosophy in the plan: indoor GPS is only ever an
//  assist (5-20m accuracy, no floor/elevation signal), never ground truth -
//  manual tap-to-place/drag-to-adjust in FloorPlanPinPlacementView is the
//  reliable primary interaction.
//
//  Sign conventions (must match how FloorPlanCalibrationView derives
//  rotationDegrees - see that file's comments):
//   - Image pixel space: x increases rightward, y increases DOWNWARD (row 0 = top).
//   - Local ground plane: "east" and "north" meters offset from the image's
//     calibrated center pixel.
//   - rotationDegrees is the CLOCKWISE rotation (matching SwiftUI's
//     .rotationEffect - positive = clockwise) that was applied to the
//     rendered image, as rasterized, to align it with true north on the
//     satellite map during calibration. At rotationDegrees == 0, the image's
//     "up" (toward row 0) points true north and "right" points east.
//

import CoreGraphics
import Foundation

enum FloorPlanGeoreferencingService {
    /// Standard approximation for meters per degree of latitude; adequate at
    /// building/site scale (varies <0.5% across the whole range of latitudes).
    private static let metersPerDegreeLatitude = 111_320.0

    private static func metersPerDegreeLongitude(atLatitudeDegrees lat: Double) -> Double {
        metersPerDegreeLatitude * cos(lat * .pi / 180)
    }

    /// Maps a GPS coordinate onto the floor plan's pixel space, e.g. to show a
    /// GPS-suggested pin location. Returns nil if the plan isn't calibrated.
    static func pixelCoordinate(for gpsLat: Double, gpsLng: Double, on floorPlan: ProjectFloorPlan) -> CGPoint? {
        guard let centerLat = floorPlan.centerLat,
              let centerLng = floorPlan.centerLng,
              let metersPerPixel = floorPlan.metersPerPixel, metersPerPixel > 0,
              let widthPx = floorPlan.imageWidthPx,
              let heightPx = floorPlan.imageHeightPx
        else { return nil }

        let metersPerDegreeLng = metersPerDegreeLongitude(atLatitudeDegrees: centerLat)
        let northMeters = (gpsLat - centerLat) * metersPerDegreeLatitude
        let eastMeters = (gpsLng - centerLng) * metersPerDegreeLng

        // Ground-plane offset expressed in screen axes (x = east, y = south,
        // matching image-space "down"), then rotated by -rotationDegrees to
        // undo the calibration rotation and land back in the image's own
        // (unrotated, as-rasterized) pixel axes.
        let screenX = eastMeters
        let screenY = -northMeters
        let theta = -floorPlan.rotationDegrees * .pi / 180
        let cosT = cos(theta)
        let sinT = sin(theta)
        let dxImage = (screenX * cosT - screenY * sinT) / metersPerPixel
        let dyImage = (screenX * sinT + screenY * cosT) / metersPerPixel

        return CGPoint(x: CGFloat(widthPx / 2 + dxImage), y: CGFloat(heightPx / 2 + dyImage))
    }

    /// Maps a pixel on the floor plan's rendered image back to a GPS
    /// coordinate, e.g. to record where the user manually dropped a pin.
    /// Returns nil if the plan isn't calibrated.
    static func gpsCoordinate(forPixelX x: Double, y: Double, on floorPlan: ProjectFloorPlan) -> (lat: Double, lng: Double)? {
        guard let centerLat = floorPlan.centerLat,
              let centerLng = floorPlan.centerLng,
              let metersPerPixel = floorPlan.metersPerPixel, metersPerPixel > 0,
              let widthPx = floorPlan.imageWidthPx,
              let heightPx = floorPlan.imageHeightPx
        else { return nil }

        let dxImage = x - widthPx / 2
        let dyImage = y - heightPx / 2

        // Rotate the image-space offset by +rotationDegrees (the same
        // clockwise rotation applied during calibration) to land in screen
        // axes (x = east, y = south).
        let theta = floorPlan.rotationDegrees * .pi / 180
        let cosT = cos(theta)
        let sinT = sin(theta)
        let screenX = (dxImage * cosT - dyImage * sinT) * metersPerPixel
        let screenY = (dxImage * sinT + dyImage * cosT) * metersPerPixel

        let eastMeters = screenX
        let northMeters = -screenY

        let metersPerDegreeLng = metersPerDegreeLongitude(atLatitudeDegrees: centerLat)
        let lat = centerLat + northMeters / metersPerDegreeLatitude
        let lng = centerLng + eastMeters / metersPerDegreeLng
        return (lat: lat, lng: lng)
    }
}
