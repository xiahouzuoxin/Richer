import Foundation
import CoreGraphics
import ImageIO

enum OCRError: LocalizedError {
    case noText
    var errorDescription: String? { String(localized: "No text recognized in the captured region.") }
}

actor OCRService {
    private static let shared = OCRService()
    private var worker: AgentPipe?
    private var retirement: Task<Void,Never>?
    private var busy = false
    private var waiters: [CheckedContinuation<Void,Never>] = []

    static func recognize(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        return try await shared.read { image }
    }

    // Queued requests keep only compressed bytes until the worker is free.
    static func recognize(jpeg:Data) async throws -> String {
        try Task.checkCancellation()
        return try await shared.read {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData,nil),
                  let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { throw DocumentReader.invalid }
            return image
        }
    }

    // Serialize the entire exchange, including across suspension points.
    private func read(_ decode:@Sendable () throws -> CGImage) async throws -> String {
        if busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        retirement?.cancel()
        defer {
            if !waiters.isEmpty { waiters.removeFirst().resume() }
            else {
                busy = false
                retirement = Task {
                    do { try await Task.sleep(for:.seconds(ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 3),tolerance:.milliseconds(200)) } catch { return }
                    if !Task.isCancelled && !busy { shutdown() }
                }
            }
        }
        try Task.checkCancellation()
        // Render once to a bounded sRGB buffer. Encoding TIFF here can retain
        // several additional full-resolution copies in the host process.
        let image = try decode()
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 65536, height <= 65536,
              width * height <= 64 * 1024 * 1024 else { throw TaskIssue("OCR image too large.") }
        var bytes = Data(count:width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data:raw.baseAddress,width:width,height:height,
                bitsPerComponent:8,bytesPerRow:4*width,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw TaskIssue("Invalid OCR image.") }
            context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
        try Task.checkCancellation()
        if worker == nil {
            let directory = Bundle.main.executableURL!.deletingLastPathComponent()
            worker = try AgentPipe(binary:directory.appendingPathComponent("RicherOCR"),
                                   arguments:[],directory:directory,name:"OCR")
        }
        guard let worker else { throw TaskIssue("OCR unavailable.") }
        let response: AgentObject
        do {
            let dimensions = [UInt32(width).bigEndian, UInt32(height).bigEndian]
            try await worker.sendBytes(dimensions.withUnsafeBytes { Data($0) })
            try await worker.sendBytes(bytes)
            // Vision owns its own copy while recognition is running.
            bytes = Data()
            response = try await worker.receive(until:.now.advanced(by:.seconds(60)))
        } catch {
            shutdown()
            throw error
        }
        try Task.checkCancellation()
        guard let text = response["text"] as? String else { throw TaskIssue(response["error"] as? String ?? "OCR failed.") }
        guard !text.isEmpty else { throw OCRError.noText }
        return text
    }

    private func shutdown() {
        worker?.close()
        worker = nil
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
