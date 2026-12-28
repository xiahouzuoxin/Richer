import AVFoundation
import Foundation

/// Render a fixed phrase to transient buffers. Never touch system volume or the microphone.
private final class BufferCount: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var finished = false
    var result: (Int, Bool) { lock.withLock { (frames, finished) } }
    func add(_ length: Int) {
        lock.withLock {
            frames += length
            if length == 0 { finished = true }
        }
    }
}

@main struct SpeechOutputTests {
    @MainActor static func main() async throws {
        for (language, phrase) in [("en-US", "A short speech test."), ("zh-CN", "这是一段语音测试。")] {
            let counters = BufferCount()
            let speaker = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: phrase)
            guard let voice = AVSpeechSynthesisVoice(language: language) else {
                print("SKIP: Voice unavailable", language)
                continue
            }
            utterance.voice = voice
            speaker.write(utterance) { buffer in
                if let pcm = buffer as? AVAudioPCMBuffer { counters.add(Int(pcm.frameLength)) }
            }
            for _ in 0..<500 {
                if counters.result.1 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let (count, _) = counters.result
            guard count > 0 else { fatalError("No audio frames for \(language)") }
            print("PASS: speech synthesis", language, count, "frames")
            withExtendedLifetime(speaker) {}
        }
    }
}
