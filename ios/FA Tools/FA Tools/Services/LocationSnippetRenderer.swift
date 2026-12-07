//
//  LocationSnippetRenderer.swift
//  FA Tools
//
//  Renders the auto-generated "location photo" for a line item: a zoomed-in
//  crop of a calibrated floor plan centered on the device's current GPS fix,
//  with a single dot marking that point. Sized and shaped like a normal photo
//  so it sits naturally in the .location slot beside a real site photo.
//
//  There is exactly one point per item and it always means "you are here", so
//  there is no label - and the whole value is in the zoom: a dot on a
//  full-page plan says nothing a reader can act on, which is exactly why the
//  report shows this crop per line item and no whole-plan map anywhere.
//
//  Because the crop is centered on a raw GPS fix (5-20m indoors, no floor
//  signal), this is an assist, never ground truth - CameraCaptureView shows the
//  same render live so the user can switch it off when the dot looks wrong,
//  and manual tap-to-place in FloorPlanPinPlacementView remains the reliable
//  path. See FloorPlanGeoreferencingService's header for the same reasoning.
//
//  That manual path renders through here too, via
//  render(floorPlan:pixelPoint:cropRadiusMeters:): a pin the user placed by hand
//  IS the location photo now (FloorPlanPinPlacementView), and it has to be the
//  same picture at the same zoom as an auto-captured one, so both entry points
//  share the crop/draw code below.
//

import CoreGraphics
import Foundation
import UIKit

enum LocationSnippetRenderer {
    /// Half-width of the window, in real-world meters, for every caller that
    /// doesn't ask for something else. 5m out from the dot (a 10m square) is
    /// deliberately room-scale: the printed location cell is roughly a fifth of
    /// the width of the description photo beside it, so anything wider than a
    /// room or two reduces to an unreadable grey texture with a dot on it. The
    /// live calibrations in this project sit at 0.024-0.042 m/px, which puts
    /// that window at ~240-420 raster pixels - a legible close-up, versus the
    /// 700-1240px (i.e. most or all of a 2200x1237 plan) the previous 15m
    /// default produced on the very same plans.
    ///
    /// `nonisolated` because it is a default argument below, and those are
    /// evaluated in the *caller's* isolation - under this target's
    /// MainActor-by-default isolation, a MainActor-isolated constant there is a
    /// concurrency warning at every call site.
    ///
    /// Raised from 5m to 10m (a 20m square) after field feedback that the
    /// room-scale crop gave too little context to tell where the pin was. The
    /// crop/output pixel caps below were raised with it so the wider window
    /// stays legible instead of being squeezed back down to the old detail.
    nonisolated static let defaultCropRadiusMeters: Double = 10
    /// Crop side, in raster pixels, below which a literal `cropRadiusMeters`
    /// window would be too few pixels to read once scaled up to thumbnail/photo
    /// size (a coarsely-scaled plan - one pixel covering a large distance - can
    /// put a room-scale radius inside a couple of dozen pixels).
    private static let minCropPixels: CGFloat = 240
    /// Upper bound on the crop, so a finely-scaled plan (many pixels per meter)
    /// still yields a tight close-up rather than a wide area shot.
    private static let maxCropPixels: CGFloat = 1200
    /// Longest edge of the returned image. The snippet prints small by design
    /// (see `defaultCropRadiusMeters`), so this is sized for that cell rather
    /// than for full-page viewing - it also keeps the per-item JPEG from
    /// bloating an exported .docx.
    private static let maxOutputPixels: CGFloat = 720

    /// Crops a zoomed-in region of `floorPlan`'s rendered raster centered on
    /// `gpsLat`/`gpsLng` (mapped to pixel space by
    /// FloorPlanGeoreferencingService), draws a single dot marker at that point,
    /// and returns the result. Thin GPS-to-pixel front door onto
    /// `render(floorPlan:pixelPoint:cropRadiusMeters:)` below, so the auto-capture
    /// and manual-pin paths share one crop/draw implementation and one zoom.
    ///
    /// Returns nil only for genuine failures: the plan isn't calibrated, its
    /// declared dimensions are unusable, or the raster can't be loaded (purged
    /// local copy while offline). A fix that maps *outside* the raster is not a
    /// failure - see the clamping note below - so a calibrated plan with a
    /// loadable raster always produces an image.
    static func render(
        floorPlan: ProjectFloorPlan,
        gpsLat: Double,
        gpsLng: Double,
        cropRadiusMeters: Double = defaultCropRadiusMeters
    ) async -> UIImage? {
        guard let pinSpacePoint = FloorPlanGeoreferencingService.pixelCoordinate(
            for: gpsLat, gpsLng: gpsLng, on: floorPlan
        ) else { return nil }
        return await render(
            floorPlan: floorPlan,
            pixelPoint: pinSpacePoint,
            cropRadiusMeters: cropRadiusMeters
        )
    }

    /// Pixel-space twin of the GPS entry point above, for a pin the user placed
    /// by hand (FloorPlanPinPlacementView): the tap/drag already yields a point
    /// in the plan's *declared* pixel space - the same space
    /// `FieldReportItemPhoto.floorX/floorY` is stored in and the same space
    /// `FloorPlanGeoreferencingService.pixelCoordinate` returns - so there is
    /// nothing to georeference and no GPS fix to be wrong about. Everything from
    /// the crop onward is identical, so a manually pinned snippet and an
    /// auto-captured one are the same picture at the same zoom.
    static func render(
        floorPlan: ProjectFloorPlan,
        pixelPoint: CGPoint,
        cropRadiusMeters: Double = defaultCropRadiusMeters
    ) async -> UIImage? {
        guard let metersPerPixel = floorPlan.metersPerPixel, metersPerPixel > 0 else { return nil }

        // Shared load-and-cache path (see FloorPlanPinRenderer.loadRaster).
        guard let base = await FloorPlanPinRenderer.loadRaster(floorPlan: floorPlan) else { return nil }
        let rasterSize = base.size
        guard rasterSize.width > 0, rasterSize.height > 0 else { return nil }

        // `pixelPoint` is in the plan's *declared* pixel space
        // (imageWidthPx/imageHeightPx) - true of both entry points: what
        // pixelCoordinate() returns, and the space stored pins live in; the
        // bytes on disk can differ if a plan was re-rasterized later, so map
        // across explicitly instead of assuming they match.
        var pinSpaceSize = CGSize(width: floorPlan.imageWidthPx ?? 0, height: floorPlan.imageHeightPx ?? 0)
        if pinSpaceSize.width <= 0 || pinSpaceSize.height <= 0 {
            pinSpaceSize = rasterSize
        }
        let scaleX = rasterSize.width / pinSpaceSize.width
        let scaleY = rasterSize.height / pinSpaceSize.height
        let center = CGPoint(x: pixelPoint.x * scaleX, y: pixelPoint.y * scaleY)

        // Non-finite would be a broken calibration (a zero/NaN scale factor),
        // not a distant fix - there is no nearest valid pixel to fall back to.
        guard center.x.isFinite, center.y.isFinite else { return nil }

        // A point landing outside the raster is NORMAL, not a failure: real
        // fixes carry 5-20m+ of error, a plan's footprint is finite (the live
        // calibrations here are 30-90m across), and the calibrated center is
        // wherever the user parked the overlay on the map - not necessarily
        // where they are standing. Returning nil for that produced a permanent
        // "No map fix" placeholder; clamp to the nearest point on the raster and
        // render an approximate, edge-hugging dot instead. That is the whole
        // premise of the live preview in CameraCaptureView - the user *looks* at
        // the dot and switches the snippet off when it's wrong - and a dot
        // pinned to the edge, with the plan visible on one side and blank on
        // the other, reads as "off the plan, that way" far better than a blank
        // panel. The crop window below is always centered on this point and
        // never shifts (see `makeCropRect`), so clamping the point itself is
        // what keeps *any* of the raster in frame at all when the raw fix is
        // off the plan - without it the window could land entirely outside the
        // raster and the snippet would be all white with no context.
        let clampedCenter = CGPoint(
            x: min(max(center.x, 0), rasterSize.width),
            y: min(max(center.y, 0), rasterSize.height)
        )

        let cropRect = makeCropRect(
            around: clampedCenter,
            cropRadiusMeters: cropRadiusMeters,
            metersPerPixel: metersPerPixel,
            declaredToRasterScale: scaleX
        )
        return draw(base: base, cropRect: cropRect, dotCenter: clampedCenter, rasterSize: rasterSize)
    }

    // MARK: - Geometry

    /// The crop window in raster pixels: `cropRadiusMeters` around `center`,
    /// clamped to a legible pixel range, and centered EXACTLY on `center` -
    /// deliberately never panned to stay inside the raster. The pin must always
    /// land dead-center in the output snippet, with no exceptions; a window
    /// that shifted to avoid the raster's edge would put the pin off-center
    /// instead (the bug this replaces). `draw` below is responsible for
    /// filling whatever part of this window falls outside the raster with
    /// white rather than raster content.
    private static func makeCropRect(
        around center: CGPoint,
        cropRadiusMeters: Double,
        metersPerPixel: Double,
        declaredToRasterScale: CGFloat
    ) -> CGRect {
        let requestedSide = CGFloat(2 * cropRadiusMeters / metersPerPixel) * declaredToRasterScale
        let side = min(max(requestedSide, minCropPixels), maxCropPixels)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    // MARK: - Drawing

    /// `loadRaster` returns a `scale == 1` UIImage either way (`UIImage(data:)`
    /// / `UIImage(contentsOfFile:)` on an unsuffixed file), so `base.size` is a
    /// true pixel count and forcing the renderer to `scale = 1` keeps the crop
    /// arithmetic 1:1.
    ///
    /// `cropRect` is centered on `dotCenter` by construction (`makeCropRect`)
    /// but is NOT guaranteed to lie inside `rasterSize` - a pin near an edge
    /// produces a window that overhangs it. The canvas starts solid white and
    /// only the portion of `cropRect` that intersects the raster is drawn, so
    /// the overhang stays white instead of pulling the window - and the dot -
    /// off-center.
    private static func draw(base: UIImage, cropRect: CGRect, dotCenter: CGPoint, rasterSize: CGSize) -> UIImage? {
        guard cropRect.width > 0, cropRect.height > 0 else { return nil }

        let outputScale = min(1, maxOutputPixels / max(cropRect.width, cropRect.height))
        let outputSize = CGSize(
            width: max(1, (cropRect.width * outputScale).rounded()),
            height: max(1, (cropRect.height * outputScale).rounded())
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)

        // Sized off the output rather than the source so the dot reads the same
        // whether the crop came from a 900px scan or a 4000px CAD export. A
        // Generously sized on purpose: this image prints at a fifth of the row
        // width, next to a description photo taking the other four fifths, and
        // the one thing a reader must still see at that size is where the dot is.
        let diameter = min(max(min(outputSize.width, outputSize.height) * 0.11, 16), 80)
        let dot = CGPoint(
            x: (dotCenter.x - cropRect.minX) * outputScale,
            y: (dotCenter.y - cropRect.minY) * outputScale
        )

        // The part of the ideal window that actually has raster pixels behind
        // it, expressed in raster space; empty when the window has drifted
        // completely off the plan (still possible if a future caller passes an
        // unclamped `dotCenter`).
        let visibleRasterRect = cropRect.intersection(CGRect(origin: .zero, size: rasterSize))

        return renderer.image { context in
            let cg = context.cgContext
            // An opaque context starts undefined, and PDF rasterizations can
            // carry transparency that would otherwise show through as black.
            // This is also what shows through for the part of `cropRect` (if
            // any) that falls outside the raster - the white-fill requirement.
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: outputSize))

            if !visibleRasterRect.isEmpty {
                cg.saveGState()
                // Clip to just the visible portion's footprint on the canvas so
                // the draw call below can't paint over the white margin even by
                // a rounding hair.
                cg.clip(to: CGRect(
                    x: (visibleRasterRect.minX - cropRect.minX) * outputScale,
                    y: (visibleRasterRect.minY - cropRect.minY) * outputScale,
                    width: visibleRasterRect.width * outputScale,
                    height: visibleRasterRect.height * outputScale
                ))
                // Draw the whole plan scaled into place with the crop's origin
                // shifted off-canvas; the clip above (and the canvas bounds)
                // keep only the raster-backed region actually painted.
                base.draw(in: CGRect(
                    x: -cropRect.minX * outputScale,
                    y: -cropRect.minY * outputScale,
                    width: base.size.width * outputScale,
                    height: base.size.height * outputScale
                ))
                cg.restoreGState()
            }

            let circleRect = CGRect(
                x: dot.x - diameter / 2,
                y: dot.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            // Accent orange fill, white ring, soft drop shadow, and no label -
            // there is only ever one dot here and it always means "here".
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: diameter * 0.04), blur: diameter * 0.12,
                         color: UIColor.black.withAlphaComponent(0.35).cgColor)
            cg.setFillColor(Palette.accentOrange.cgColor)
            cg.fillEllipse(in: circleRect)
            cg.restoreGState()

            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(max(diameter * 0.12, 1))
            cg.strokeEllipse(in: circleRect)
        }
    }

    /// UIColor twin of FAColor.accentOrange / DocxColor.accentOrange - same hex,
    /// third representation. Keep in sync with Design/FATheme.swift.
    private enum Palette {
        static let accentOrange = UIColor(red: 0xE6 / 255, green: 0x6A / 255, blue: 0x1A / 255, alpha: 1)
    }
}
