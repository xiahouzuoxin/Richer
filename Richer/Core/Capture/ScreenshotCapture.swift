import AppKit
import ScreenCaptureKit

enum ScreenshotCapture {
    /// The region picker belongs to one display. ScreenCaptureKit expects
    /// display-local points measured from its top left, including on Retina.
    static func sourceRect(_ region: CGRect, display: CGRect) -> CGRect? {
        let clipped = region.intersection(display)
        guard !clipped.isEmpty else { return nil }
        return CGRect(x: clipped.minX - display.minX, y: display.maxY - clipped.maxY,
                      width: clipped.width, height: clipped.height)
    }

    @MainActor static func window(_ app:String) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let windows = content.windows.filter { window in
            guard let owner = window.owningApplication, window.windowLayer == 0, !window.frame.isEmpty else { return false }
            return owner.bundleIdentifier == app || owner.applicationName == app
        }
        guard windows.count == 1, let window = windows.first else {
            throw ToolFailure("No unique visible window. Ask the user to select a region.")
        }
        try Task.checkCancellation()
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let config = SCStreamConfiguration()
        let size = window.frame.size
        let scale = min(CGFloat(filter.pointPixelScale), 4096 / max(size.width,size.height))
        config.width = max(1,Int(size.width * scale))
        config.height = max(1,Int(size.height * scale))
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
    }

    @MainActor static func capture(rect: CGRect) async -> CGImage? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let crop = sourceRect(rect, display: screen.frame) else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { return nil }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = crop
            config.width = max(1, Int((crop.width * screen.backingScaleFactor).rounded()))
            config.height = max(1, Int((crop.height * screen.backingScaleFactor).rounded()))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }
}
