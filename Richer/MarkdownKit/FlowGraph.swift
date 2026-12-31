import SwiftUI

/// A bounded, non-executable subset. Keep the original fence on any structural failure.
struct FlowGraph {
  enum Shape { case box, rounded, decision, circle }
  enum Kind { case flow, sequence, pie }
  enum Line { case arrow, dashed, plain, inheritance }
  struct Edge {
    let from: Int
    let to: Int
    let label: String
    var line: Line = .arrow
  }
  struct Paint {
    var fill: NSColor?
    var ink: NSColor?
    var stroke: NSColor?
  }
  var kind = Kind.flow
  var names = [String]()
  var shapes = [Shape]()
  var paints = [Int: Paint]()
  var edges = [Edge]()
  var positions = [CGPoint]()
  var sizes = [CGSize]()
  var extent = CGSize.zero
  var horizontal = false
  var title = ""
  var values = [Double]()
  var routes = [[CGPoint]]()

  private static let breaks = try! NSRegularExpression(
    pattern: "<br\\s*/?>", options: .caseInsensitive)
  private static let identifier = try! NSRegularExpression(pattern: "^[\\p{L}_0-9][\\p{L}0-9_.-]*$")
  private static func label(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespaces)
    if text.first == "\"", text.last == "\"", text.count > 1 {
      text = String(text.dropFirst().dropLast())
    }
    guard !text.isEmpty, text.utf8.count <= 384, !text.contains("\"") else { return nil }
    text = breaks.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
    guard text.split(separator: "\n", omittingEmptySubsequences: false).count <= 6,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  private static func color(_ raw: String) -> NSColor? {
    guard raw.first == "#", [4, 7].contains(raw.count) else { return nil }
    let hex =
      raw.count == 4 ? raw.dropFirst().map { "\($0)\($0)" }.joined() : String(raw.dropFirst())
    guard let rgb = UInt32(hex, radix: 16) else { return nil }
    return NSColor(
      srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
      blue: CGFloat(rgb & 255) / 255, alpha: 1)
  }

  private mutating func node(_ raw: String, ids: inout [String: Int]) -> Int? {
    let text = raw.trimmingCharacters(in: .whitespaces)
    let key = String(text.prefix { !"[({".contains($0) })
    guard Self.identifier.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
    else { return nil }
    let id = ids[key] ?? names.count
    if id == names.count {
      guard id < 24 else { return nil }
      ids[key] = id
      names.append(key)
      shapes.append(.box)
    }
    let suffix = text.dropFirst(key.count)
    if suffix.isEmpty { return id }
    let forms: [(String, String, Shape)] = [
      ("([", "])", .rounded), ("((", "))", .circle), ("[", "]", .box), ("(", ")", .rounded),
      ("{", "}", .decision),
    ]
    guard let (left, right, shape) = forms.first(where: { suffix.hasPrefix($0.0) }),
      suffix.hasSuffix(right)
    else { return nil }
    let body = String(suffix.dropFirst(left.count).dropLast(right.count))
    guard body.hasPrefix("\"") || !body.contains(where: { "[]{}()".contains($0) }),
      let label = Self.label(body)
    else { return nil }
    names[id] = label
    shapes[id] = shape
    return id
  }

  private mutating func style(_ raw: String, ids: [String: Int]) -> Bool {
    let fields = raw.split(maxSplits: 2, whereSeparator: \.isWhitespace)
    guard fields.count == 3, let i = ids[String(fields[1])] else { return false }
    var paint = paints[i] ?? Paint()
    for pair in fields[2].split(separator: ",") {
      let kv = pair.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
      guard kv.count == 2, let c = Self.color(kv[1]) else { return false }
      switch kv[0] {
      case "fill": paint.fill = c
      case "color": paint.ink = c
      case "stroke": paint.stroke = c
      default: return false
      }
    }
    paints[i] = paint
    return true
  }

  init?(_ source: String) {
    guard source.utf8.count <= 8192, !Task.isCancelled else { return nil }
    let lines = source.split { $0.isNewline || $0 == ";" }.map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
    guard let header = lines.first, lines.count <= 100 else { return nil }
    let words = header.split(whereSeparator: \.isWhitespace)
    let state = header == "stateDiagram-v2" || header == "stateDiagram"
    let classes = header == "classDiagram"
    if header == "mindmap" {
      var stack = [(indent: Int, id: Int)]()
      var ids = [String: Int]()
      for row in source.split(whereSeparator: \.isNewline).dropFirst() {
        let body = row.trimmingCharacters(in: .whitespaces)
        if body.isEmpty || body.hasPrefix("%%") { continue }
        let indent = row.prefix(while: \.isWhitespace).count
        while let parent = stack.last, parent.indent >= indent { stack.removeLast() }
        guard !stack.isEmpty || names.isEmpty, !body.hasPrefix("::") else { return nil }
        let key = "branch" + String(names.count)
        let value = body.contains(where: { "[({".contains($0) }) ? body : key + "[\"" + body + "\"]"
        let expected = names.count
        guard let id = node(value, ids: &ids), id == expected,
          names[id].count <= 100
        else { return nil }
        if let parent = stack.last {
          edges.append(Edge(from: parent.id, to: id, label: "", line: .plain))
        }
        stack.append((indent, id))
      }
      guard !edges.isEmpty else { return nil }
      horizontal = true
      layout(reverse: false)
      guard extent.width <= 5400, extent.height <= 4600 else { return nil }
      return
    }
    if words.first == "pie" {
      kind = .pie
      if header.hasPrefix("pie title ") {
        title = String(header.dropFirst(10))
      } else if header != "pie" {
        return nil
      }
      guard title.count <= 60 else { return nil }
    } else if header == "sequenceDiagram" {
      kind = .sequence
    } else if !state && !classes {
      guard words.count == 2, ["graph", "flowchart"].contains(words[0]),
        ["LR", "TD", "TB", "RL", "BT"].contains(words[1])
      else { return nil }
      horizontal = words[1] == "LR" || words[1] == "RL"
    }
    var ids = [String: Int]()
    var styles = [String]()
    for line in lines.dropFirst() {
      guard !Task.isCancelled else { return nil }
      if kind == .pie {
        guard let colon = line.lastIndex(of: ":"), line.first == "\"", names.count < 12,
          let name = Self.label(String(line[..<colon])), name.count <= 36,
          let amount = Double(
            line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)),
          amount.isFinite, amount >= 0
        else { return nil }
        values.append(amount)
        names.append(name)
        continue
      }
      if kind == .flow && line.hasPrefix("style ") {
        styles.append(line)
        continue
      }
      if kind == .sequence {
        if line.hasPrefix("participant ") || line.hasPrefix("actor ") {
          let fields = line.drop(while: { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
            .components(separatedBy: " as ")
          guard fields.count <= 2, let i = node(fields[0], ids: &ids) else { return nil }
          if fields.count == 2 {
            guard let name = Self.label(fields[1]) else { return nil }
            names[i] = name
          }
          continue
        }
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let label = Self.label(String(parts[1])), label.count <= 64 else {
          return nil
        }
        let dashed = parts[0].contains("-->>")
        let pair = parts[0].components(separatedBy: dashed ? "-->>" : "->>")
        guard pair.count == 2, let a = node(pair[0], ids: &ids), let b = node(pair[1], ids: &ids),
          a != b, edges.count < 32
        else { return nil }
        edges.append(Edge(from: a, to: b, label: label, line: dashed ? .dashed : .arrow))
        continue
      }
      if classes, line.contains("<|--") {
        let pair = line.components(separatedBy: "<|--")
        guard pair.count == 2, let a = node(pair[0], ids: &ids), let b = node(pair[1], ids: &ids),
          edges.count < 32
        else { return nil }
        edges.append(Edge(from: a, to: b, label: "", line: .inheritance))
        continue
      }
      let op = line.contains("-->") ? "-->" : line.contains("-.->") ? "-.->" : "---"
      var previous: Int?
      var pendingLabel = ""
      let fragments = line.components(separatedBy: op)
      for (index, fragment) in fragments.enumerated() {
        var part = fragment.trimmingCharacters(in: .whitespaces)
        var label = pendingLabel
        pendingLabel = ""
        if part.first == "|", let end = part.dropFirst().firstIndex(of: "|"), previous != nil {
          guard label.isEmpty,
            let value = Self.label(String(part.dropFirst().prefix { $0 != "|" })), value.count <= 28
          else { return nil }
          label = value
          part = part[part.index(after: end)...].trimmingCharacters(in: .whitespaces)
        }
        if op == "-->", index + 1 < fragments.count, let divider = part.range(of: " -- "),
          !part[..<divider.lowerBound].contains("\"")
        {
          guard let value = Self.label(String(part[divider.upperBound...])), value.count <= 28
          else { return nil }
          pendingLabel = value
          part = String(part[..<divider.lowerBound])
        }
        if state && part == "[*]" { part = previous == nil ? "__start((●))" : "__end((◉))" }
        guard let i = node(part, ids: &ids) else { return nil }
        if let a = previous {
          guard edges.count < 40 else { return nil }
          edges.append(
            Edge(
              from: a, to: i, label: label,
              line: op == "---" ? .plain : op == "-.->" ? .dashed : .arrow))
        }
        previous = i
      }
    }
    if kind == .pie {
      let total = values.reduce(0, +)
      guard total > 0, total.isFinite else { return nil }
      extent = CGSize(width: 530, height: max(240, CGFloat(names.count) * 23 + 38))
      return
    }
    guard !edges.isEmpty, names.allSatisfy({ $0.count <= 120 }),
      styles.allSatisfy({ style($0, ids: ids) })
    else { return nil }
    if kind == .sequence {
      guard names.allSatisfy({ $0.count <= 22 && !$0.contains("\n") }) else { return nil }
      extent = CGSize(width: CGFloat(names.count) * 220, height: CGFloat(edges.count) * 76 + 64)
      return
    }
    layout(reverse: words.last == "RL" || words.last == "BT")
    guard extent.width <= 5400, extent.height <= 4600 else { return nil }
  }

  // Remove DFS back edges only for ranking. Route them, self loops and
  // cross-rank links outside the node bands so they never pierce a label.
  private mutating func layout(reverse: Bool) {
    let links = edges
    var mark = Array(repeating: 0, count: names.count)
    var order = [Int]()
    func visit(_ i: Int) {
      guard mark[i] == 0 else { return }
      mark[i] = 1
      for e in links where e.from == i { visit(e.to) }
      order.append(i)
    }
    for i in names.indices where !links.contains(where: { $0.to == i }) { visit(i) }
    for i in names.indices { visit(i) }
    var ranks = mark.map { _ in 0 }
    for i in order.reversed() {
      mark[i] = 2
      for e in links where e.from == i && mark[e.to] == 1 {
        ranks[e.to] = max(ranks[e.to], ranks[i] + 1)
      }
    }
    let last = ranks.max() ?? 0
    if reverse { ranks = ranks.map { last - $0 } }
    let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    sizes = names.indices.map { i in
      let rect = (names[i] as NSString).boundingRect(
        with: CGSize(width: 184, height: 1000),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      var w = max(84, ceil(rect.width) + 30)
      var h = max(40, ceil(rect.height) + 22)
      if shapes[i] == .decision {
        w *= 1.75
        h *= 1.8
      }
      if shapes[i] == .circle {
        w = max(w, h) * 1.3
        h = w
      }
      return CGSize(width: w, height: h)
    }
    let groups = (0...last).map { k in names.indices.filter { ranks[$0] == k } }
    let side = sizes.map { horizontal ? $0.height : $0.width }
    let depth = sizes.map { horizontal ? $0.width : $0.height }
    let spans = groups.map { group in group.reduce(CGFloat(-24)) { $0 + side[$1] + 24 } }
    let width = spans.max() ?? 0
    let swap = horizontal
    func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
      swap ? CGPoint(x: v, y: u) : CGPoint(x: u, y: v)
    }
    positions = names.map { _ in CGPoint.zero }
    var bands = [(CGFloat, CGFloat)]()
    var top: CGFloat = 28
    for (k, group) in groups.enumerated() {
      var left = 12 + (width - spans[k]) / 2
      let height = group.map { depth[$0] }.max() ?? 0
      bands.append((top, top + height))
      for i in group {
        positions[i] = point(left + side[i] / 2, top + height / 2)
        left += side[i] + 24
      }
      top += height + (swap ? 88 : 64)
    }
    var lane = width + 18
    for e in links {
      let a = e.from
      let b = e.to
      let start = ranks[a]
      let end = ranks[b]
      let sign: CGFloat = end > start ? 1 : -1
      let u = swap ? positions[a].y : positions[a].x
      let v = swap ? positions[b].y : positions[b].x
      let p = point(u, (bands[start].0 + bands[start].1 + sign * depth[a]) / 2)
      let q = point(v, (bands[end].0 + bands[end].1 - sign * depth[b]) / 2)
      let outgoing = sign > 0 ? bands[start].1 + 15 : bands[start].0 - 15
      let incoming = sign > 0 ? bands[end].0 - 15 : bands[end].1 + 15
      if abs(end - start) == 1 && (end > start) != reverse {
        routes.append([p, point(u, outgoing), point(v, incoming), q])
      } else {
        lane += 16
        routes.append([
          p, point(u, outgoing), point(lane, outgoing), point(lane, incoming), point(v, incoming),
          q,
        ])
      }
    }
    let limit = point(lane + 18, bands[last].1 + 28)
    extent = CGSize(width: limit.x, height: limit.y)
  }
}

struct FlowCanvas: View {
  let graph: FlowGraph
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    ScrollView(.horizontal) {
      Canvas { context, _ in
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        context.withCGContext { cg in
          appearance?.performAsCurrentDrawingAppearance { graph.draw(in: cg) }
        }
      }.frame(width: graph.extent.width, height: graph.extent.height)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      graph.kind == .pie
        ? graph.names.indices.map { graph.names[$0] + " " + String(graph.values[$0]) }.joined(
          separator: ", ")
        : graph.edges.map { graph.names[$0.from] + " → " + $0.label + " " + graph.names[$0.to] }
          .joined(separator: ", "))
  }
}

extension FlowGraph {
  func draw(in cg: CGContext) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    defer { NSGraphicsContext.restoreGraphicsState() }
    switch kind {
    case .flow: drawFlow(cg)
    case .pie: drawPie(cg)
    case .sequence: drawSequence(cg)
    }
  }

  private func text(
    _ label: String, in rect: CGRect, size: CGFloat = 13, color: NSColor = .labelColor,
    background: Bool = false
  ) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
      .paragraphStyle: paragraph, .foregroundColor: color,
      .font: NSFont.systemFont(ofSize: size, weight: .medium),
    ]
    let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    let value = label as NSString
    let bounds = value.boundingRect(with: rect.size, options: options, attributes: attributes)
    let h = min(rect.height, ceil(bounds.height) + 1)
    let area = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)
    if background {
      NSColor.textBackgroundColor.setFill()
      NSBezierPath(roundedRect: area, xRadius: 4, yRadius: 4).fill()
    }
    value.draw(with: area, options: options, attributes: attributes)
  }

  private func line(_ points: [CGPoint], _ style: Line, _ cg: CGContext) {
    cg.saveGState()
    defer { cg.restoreGState() }
    cg.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
    cg.setLineWidth(1.3)
    if style == .dashed { cg.setLineDash(phase: 0, lengths: [5, 3]) }
    cg.addLines(between: points)
    cg.strokePath()
    guard style != .plain else { return }
    let parent = style == .inheritance
    let end = points[parent ? 0 : points.count - 1]
    let prev = points[parent ? 1 : points.count - 2]
    let angle = atan2(prev.y - end.y, prev.x - end.x)
    cg.move(to: end)
    for d in [-0.45, 0.45] {
      cg.addLine(to: CGPoint(x: end.x + cos(angle + d) * 9, y: end.y + sin(angle + d) * 9))
    }
    cg.closePath()
    cg.setFillColor((parent ? NSColor.textBackgroundColor : NSColor.secondaryLabelColor).cgColor)
    cg.drawPath(using: parent ? .fillStroke : .fill)
  }

  static func contrastingInk(_ color:NSColor) -> NSColor {
    guard let rgb = color.usingColorSpace(.sRGB) else { return .labelColor }
    func linear(_ c:CGFloat) -> CGFloat {
      c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    let lum = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    return lum < 0.179 ? .white : .black
  }

  private func drawFlow(_ cg: CGContext) {
    for (e, points) in zip(edges, routes) { line(points, e.line, cg) }
    for (e, points) in zip(edges, routes) where !e.label.isEmpty {
      let a = points[points.count / 2 - 1]
      let b = points[points.count / 2]
      let w = min(
        extent.width,
        ceil(
          (e.label as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium)
          ]).width) + 8)
      let x = max(0, min(extent.width - w, (a.x + b.x - w) / 2))
      text(
        e.label, in: CGRect(x: x, y: (a.y + b.y) / 2 - 19, width: w, height: 38), size: 11,
        background: true)
    }
    for (i, p) in positions.enumerated() {
      let size = sizes[i]
      let shape = shapes[i]
      let box = CGRect(
        x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
      switch shape {
      case .decision:
        cg.addLines(between: [
          CGPoint(x: p.x, y: box.minY), CGPoint(x: box.maxX, y: p.y),
          CGPoint(x: p.x, y: box.maxY), CGPoint(x: box.minX, y: p.y),
        ])
        cg.closePath()
      case .circle: cg.addEllipse(in: box)
      default:
        let radius: CGFloat = shape == .rounded ? 18 : 8
        cg.addPath(
          CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
      }
      let paint = paints[i]
      let accent = NSColor.controlAccentColor
      cg.setFillColor((paint?.fill ?? accent.withAlphaComponent(0.09)).cgColor)
      cg.setStrokeColor((paint?.stroke ?? accent.withAlphaComponent(0.55)).cgColor)
      cg.drawPath(using: .fillStroke)
      let width = min(190, box.width / (shape == .decision ? 1.75 : 1) - 10)
      let ink =
        paint?.ink ?? paint?.fill.map {
          Self.contrastingInk($0)
        } ?? .labelColor
      text(
        names[i], in: CGRect(x: p.x - width / 2, y: box.minY, width: width, height: box.height),
        color: ink)
    }
  }

  private func drawSequence(_ cg: CGContext) {
    func x(_ i: Int) -> CGFloat { CGFloat(i) * 220 + 110 }
    for i in names.indices {
      text(names[i], in: CGRect(x: x(i) - 105, y: 0, width: 210, height: 40))
      cg.saveGState()
      cg.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
      cg.setLineDash(phase: 0, lengths: [4, 4])
      cg.strokeLineSegments(between: [CGPoint(x: x(i), y: 40), CGPoint(x: x(i), y: extent.height)])
      cg.restoreGState()
    }
    for (i, e) in edges.enumerated() {
      let y = 108 + CGFloat(i) * 76
      let a = x(e.from)
      let b = x(e.to)
      line([CGPoint(x: a, y: y), CGPoint(x: b, y: y)], e.line, cg)
      text(
        e.label, in: CGRect(x: min(a, b) + 8, y: y - 68, width: abs(a - b) - 16, height: 66),
        size: 12)
    }
  }

  private func drawPie(_ cg: CGContext) {
    let total = values.reduce(0, +)
    var angle = -CGFloat.pi / 2
    let center = CGPoint(x: 110, y: 130)
    text(title, in: CGRect(x: 0, y: 0, width: extent.width, height: 28))
    for i in names.indices {
      let end = angle + values[i] / total * 2 * CGFloat.pi
      let shade = NSColor(
        hue: (CGFloat(i) * 0.618).truncatingRemainder(dividingBy: 1), saturation: 0.62,
        brightness: 0.86, alpha: 1)
      cg.setFillColor(shade.cgColor)
      cg.move(to: center)
      cg.addArc(center: center, radius: 98, startAngle: angle, endAngle: end, clockwise: false)
      cg.fillPath()
      angle = end
      let y = CGFloat(i) * 23 + 40
      cg.fillEllipse(in: CGRect(x: 228, y: y - 5, width: 10, height: 10))
      text(
        names[i] + "  " + values[i].formatted(),
        in: CGRect(x: 242, y: y - 11, width: 280, height: 22))
    }
  }
}
