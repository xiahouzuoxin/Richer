import Foundation

/// A slow window must not queue one main-actor job per token. Each frame is
/// cumulative, including media and tool calls. Only superseded frames can drop.
struct ResponseFrame: Sendable {
    var text = ""
    var pictures: [Data] = []
    var calls: [FunctionCall] = []
    var complete = false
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
                    var embedded = false
                    for try await delta in source {
                        try Task.checkCancellation()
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
                        if first == nil && !delta.text.isEmpty { first = .now }
                        frame.text += delta.text
                        if embedded { continue }
                        if let end = closing {
                            let fragment = tail + delta.text
                            tail = String(fragment.suffix(end.count - 1))
                            guard fragment.contains(end) else { continue }
                            closing = nil
                        } else if ContinuousClock.now < next { continue }
                        guard !frame.text.isEmpty else { continue }
                        embedded = frame.text.contains("data:image/")
                        if automatic, let block = PlotBlock.first(frame.text), block.payload == nil {
                            let end = block.vector ? "</svg>" : "```"
                            closing = end
                            tail = String(frame.text.suffix(end.count - 1))
                        }
                        frame.produced = .now
                        sink.yield(frame)
                        next = .now.advanced(by: .milliseconds(frame.text.utf8.count < 4096 ? 33 : 66))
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
