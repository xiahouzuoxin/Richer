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
