import Foundation
import Vision

// A dimension-prefixed RGBA image in, one JSON line out. EOF releases Vision caches.
func readExactly(_ count: Int) throws -> Data? {
    var data = Data()
    while data.count < count {
        guard let chunk = try FileHandle.standardInput.read(upToCount: count - data.count), !chunk.isEmpty else { return nil }
        data.append(chunk)
    }
    return data
}

func recognize(_ image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    // Vision chooses its recognizer from the first language. Chinese recognition
    // also reads Latin text. English first can lose an entire mixed-script line.
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        .joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
}

while let header = try readExactly(8) {
    let width = header.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    let height = header.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
    guard width > 0, height > 0, width <= 65536, height <= 65536, width * height <= 64 * 1024 * 1024 else { break }
    let processed = try autoreleasepool {
        guard let data = try readExactly(width * height * 4),
              let provider = CGDataProvider(data:data as CFData),
              let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                  space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { return false }
        let response: [String:String]
        do { response = ["text":try recognize(image)] }
        catch { response = ["error":error.localizedDescription] }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(response) + Data([10]))
        return true
    }
    if !processed { break }
}
