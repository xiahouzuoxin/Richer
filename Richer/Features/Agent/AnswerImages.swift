import SwiftUI
import UniformTypeIdentifiers

@MainActor enum AnswerImage {
    static func send(_ png: Data, save: Bool) throws {
        if save {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "Richer.png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try png.write(to: url, options: .atomic)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
        }
    }
}

enum OutputPicture {
    // No remote image loads. Accept only a bounded local raster.
    nonisolated static func inline(_ value: String) -> Data? {
        guard value.hasPrefix("data:image/"), let comma = value.prefix(50).firstIndex(of: ","),
              value[..<comma].hasSuffix(";base64") else { return nil }
        return decode(String(value[value.index(after: comma)...]))
    }
    nonisolated static func decode(_ value: String) -> Data? {
        guard value.utf8.count <= 16_000_000, let bytes = Data(base64Encoded: value) else { return nil }
        return raster(bytes)
    }
    nonisolated static func raster(_ bytes: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(src) as String?, ["public.png", "public.jpeg", "org.webmproject.webp"].contains(type),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3072
              ] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])
    }
}
