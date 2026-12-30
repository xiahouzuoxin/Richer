import SwiftUI

/// Native macOS presentation of an unmodified message. Keep the original for history.
public struct RicherMarkdown: View {
    private let source: String
    private let size: Int
    private let streaming: Bool
    private let showSource: Bool

    public init(_ source: String, size: Int = 16, streaming: Bool = false, showSource: Bool = false) {
        self.source = source
        self.size = min(96, max(8, size))
        self.streaming = streaming
        self.showSource = showSource
    }

    public var body: some View {
        AnswerView(source: source, streaming: streaming)
            .environment(\.chatTextSize, size)
            .environment(\.automaticAnswer, !showSource)
            .textSelection(.enabled)
    }
}
