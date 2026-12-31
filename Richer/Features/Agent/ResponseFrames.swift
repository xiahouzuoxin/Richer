import Foundation

/// A slow window must not queue one main-actor job per token. Each frame is
/// cumulative, including media and tool calls. Only superseded frames can drop.
struct ResponseFrame: Sendable {
    var model: String?
    var text = ""
    var pictures: [Data] = []
    var calls: [FunctionCall] = []
    var complete = false
    private(set) var embedded = false

    // Inspect only new bytes plus the overlap for a split data URL.
    static func hasInlineImage(_ text: String, since offset: Int) -> Bool {
        let marker = "data:image/"
        let bytes = text.utf8.dropFirst(max(0, offset - marker.utf8.count + 1))
        guard bytes.contains(58) else { return false }
        return String(decoding: bytes, as: UTF8.self).contains(marker)
    }
    var produced = ContinuousClock.now

    static func stream(_ source: AsyncThrowingStream<TextDelta, Error>, automatic: Bool)
        -> AsyncThrowingStream<ResponseFrame, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { sink in
            let worker = Task.detached(priority: .userInitiated) {
                do {
                    var frame = ResponseFrame()
                    let start = ContinuousClock.now
                    var next = start
                    var first: ContinuousClock.Instant?
                    var closing: String?
                    var tail = ""
                    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                    var inspected = 0
                    var sawPlot = false
                    for try await delta in source {
                        try Task.checkCancellation()
                        if let model = delta.model { frame.model = model }
                        if let call = delta.call {
                            guard frame.calls.count < 16, call.arguments.utf8.count < 64000 else {
                                throw TaskIssue("Tool call too large.")
                            }
                            frame.calls.append(call)
                            continue
                        }
                        if let image = delta.image, frame.pictures.count < 4 {
                            frame.text += VisualAnswer.marker
                            frame.pictures.append(image)
                        }
                        // Model-only metadata is carried by the next cumulative frame.
                        if delta.text.isEmpty && delta.image == nil { continue }
                        if first == nil && !delta.text.isEmpty { first = .now }
                        frame.text += delta.text
                        if frame.embedded { continue }
                        if let end = closing {
                            let fragment = tail + delta.text
                            tail = String(fragment.suffix(end.count - 1))
                            guard fragment.contains(end) else { continue }
                            closing = nil
                        } else if ContinuousClock.now < next { continue }
                        guard !frame.text.isEmpty else { continue }
                        frame.embedded = hasInlineImage(frame.text, since: inspected)
                        // A split chart opener may span frames. Once a possible
                        // opener appears, retain the full grammar for that stream.
                        if automatic && !sawPlot {
                            let added = frame.text.utf8.dropFirst(inspected)
                            sawPlot = added.contains(60) || added.contains(96)
                        }
                        inspected = frame.text.utf8.count
                        if sawPlot, let block = PlotBlock.first(frame.text), block.payload == nil {
                            let end = block.vector ? "</svg>" : "```"
                            closing = end
                            tail = String(frame.text.suffix(end.count - 1))
                        }
                        frame.produced = .now
                        sink.yield(frame)
                        next = .now.advanced(by: .milliseconds(lowPower ? 80 : (frame.text.utf8.count < 4096 ? 33 : 66)))
                    }
                    try Task.checkCancellation()
                    frame.complete = true
                    frame.produced = .now
                    if CommandLine.arguments.contains("--measure-streams"), let first {
                        NSLog("[Richer] Stream first=\(start.duration(to:first)) total=\(start.duration(to:frame.produced)) bytes=\(frame.text.utf8.count)")
                    }
                    sink.yield(frame)
                    sink.finish()
                } catch { sink.finish(throwing: error) }
            }
            sink.onTermination = { _ in worker.cancel() }
        }
    }
}
