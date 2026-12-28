import Foundation
import Vision
import CoreGraphics

enum OCRError: LocalizedError {
    case noText
    var errorDescription: String? { String(localized: "No text recognized in the captured region.") }
}

enum OCRService {
    /// Recognize text in the given image. Returns the joined recognized strings,
    /// preserving block order from top-to-bottom. Throws `OCRError.noText` if Vision
    /// finds nothing.
    static func recognize(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        let text = try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US", "zh-Hans", "zh-Hant"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])
            try Task.checkCancellation()
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { throw OCRError.noText }
        return text
    }
}
