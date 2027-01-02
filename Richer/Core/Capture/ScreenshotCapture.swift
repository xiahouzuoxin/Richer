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

    struct WindowTarget: Equatable {
        let pid:pid_t
        let id:CGWindowID
        let owner:String

        // WindowServer order is front to back. Never inspect titles or return a list to the model.
        static func first(in rows:[[String:Any]],excluding ownPID:pid_t) -> Self? {
            for row in rows {
                guard row[kCGWindowLayer as String] as? Int == 0,
                      let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                      let id = row[kCGWindowNumber as String] as? CGWindowID,
                      let owner = row[kCGWindowOwnerName as String] as? String, !owner.isEmpty,
                      (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
                return Self(pid:pid,id:id,owner:owner)
            }
            return nil
        }

        static func current() throws -> Self {
            guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]],
                  let target = first(in:rows,excluding:getpid()) else {
                throw ToolFailure("No visible app window. Specify an app or select a region.")
            }
            return target
        }
    }

    @MainActor static func window(_ app:String, bound:WindowTarget? = nil,maxEdge:CGFloat = 4096) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        let windows = content.windows.filter { window in
            guard let owner = window.owningApplication, window.windowLayer == 0, !window.frame.isEmpty else { return false }
            if let bound { return window.windowID == bound.id && owner.processID == bound.pid }
            return owner.bundleIdentifier == app || owner.applicationName == app
        }
        if let bound, try WindowTarget.current() != bound {
            throw ToolFailure("The front window changed. Confirm the new target.")
        }
        guard windows.count == 1, let window = windows.first else {
            throw ToolFailure("No unique visible window. Ask the user to select a region.")
        }
        try Task.checkCancellation()
        let filter = SCContentFilter(desktopIndependentWindow:window)
        let config = SCStreamConfiguration()
        let size = window.frame.size
        let scale = min(CGFloat(filter.pointPixelScale), maxEdge / max(size.width,size.height))
        config.width = max(1,Int(size.width * scale))
        config.height = max(1,Int(size.height * scale))
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
    }

    @MainActor static func capture(rect: CGRect, overlayID:CGWindowID? = nil, excludingRicher:Bool = false,maxEdge:CGFloat? = nil) async -> CGImage? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let crop = sourceRect(rect, display: screen.frame) else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { return nil }
            // orderOut may precede the compositor by a frame. Exclude only the
            // picker for interactive screenshots, keeping Richer chats capturable.
            let hidden = content.windows.filter { window in
                window.windowID == overlayID || (excludingRicher && window.owningApplication?.processID == getpid())
            }
            let filter = SCContentFilter(display: display, excludingWindows: hidden)
            let config = SCStreamConfiguration()
            config.sourceRect = crop
            let scale = min(screen.backingScaleFactor, (maxEdge ?? .greatestFiniteMagnitude) / max(crop.width,crop.height))
            config.width = max(1, Int((crop.width * scale).rounded()))
            config.height = max(1, Int((crop.height * scale).rounded()))
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }
}
