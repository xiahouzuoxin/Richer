import SwiftUI
import Charts

struct InlineChart: Decodable {
    static let instructions = """
    For a data chart use one ```chart fenced block with compact JSON only, e.g.
    {"type":"line","title":"Daily conversion (%)","unit":"%","labels":["Mon","Tue"],"values":[1.3,1.5]}
    Use real data only, 1–64 unique labels, matching numeric values, type line or bar.
    Give a brief takeaway. Avoid SVG unless explicitly requested or a custom drawing is needed.
    """

    let title: String
    let unit: String
    let labels: [String]
    let values: [Double]
    let type: Kind
    enum Kind: String, Decodable { case line, bar }

    static func decode(_ text: String) -> Self? {
        guard text.utf8.count <= 16384,
              let spec = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
              (1...64).contains(spec.labels.count), spec.labels.count == spec.values.count,
              spec.values.allSatisfy({ $0.isFinite && abs($0) < 1e15 }),
              Set(spec.labels).count == spec.labels.count,
              spec.labels.allSatisfy({ !$0.isEmpty && $0.count <= 40 }),
              spec.title.count <= 120, spec.unit.count <= 16 else { return nil }
        return spec
    }
}

extension EnvironmentValues {
    @Entry var deferTranscriptPlots = false
}

struct NativePlot: View {
    @Environment(\.deferTranscriptPlots) private var deferred
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var visible = false
    let spec: InlineChart
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: spec.title).interfaceFont(.headline)
                .contextMenu {
                    Button("Copy chart data") {
                        let rows = zip(spec.labels,spec.values).map { "\($0)\t\($1)" }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(rows.joined(separator:"\n"),forType:.string)
                    }
                }
            if #available(macOS 15, *), deferred && !voiceOver {
                Color.clear.frame(height: 192)
                    .overlay { if visible { plot } }
                    .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            } else {
                plot
            }
        }
        .padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var plot: some View {
        Chart(spec.labels.indices, id: \.self) { i in
            let x = PlottableValue.value("Category", spec.labels[i])
            let y = PlottableValue.value("Value", spec.values[i])
            if spec.type == .bar {
                BarMark(x: x, y: y).cornerRadius(3)
            } else {
                LineMark(x: x, y: y).symbol(.circle)
            }
        }
        .chartYAxisLabel(spec.unit)
        .chartYScale(domain: .automatic(includesZero: spec.type == .bar))
        .frame(height: 192)
    }
}

struct PlotBlock {
    let before: String
    let payload: String?
    let after: String
    let vector: Bool

    static func first(_ text: String) -> Self? {
        let possible = text.utf8.withContiguousStorageIfAvailable { bytes in
            guard let start = bytes.baseAddress else { return false }
            return memchr(start, 60, bytes.count) != nil || memchr(start, 96, bytes.count) != nil
        }
        if possible == false { return nil }
        guard text.contains("<svg") || text.contains("```") else { return nil }
        guard let start = text.range(of: #"```[ \t]*(?:chart|svg)\b|<svg\b"#, options: .regularExpression) else { return nil }
        let vector = !text[start].hasSuffix("chart")
        let before = String(text[..<start.lowerBound])
        if vector {
            let item = VectorPreview.extract(text)
            return Self(before: item?.before ?? before, payload: item?.svg, after: item?.after ?? "", vector: true)
        }
        let rest = text[start.upperBound...]
        guard let end = rest.range(of: "```") else {
            return Self(before: before, payload: nil, after: "", vector: false)
        }
        return Self(before: before, payload: String(rest[..<end.lowerBound]),
                    after: String(rest[end.upperBound...]), vector: false)
    }
}
