import SwiftUI

/// Keep TextKit's layout for completed paragraphs while new tokens arrive.
struct StreamingText: NSViewRepresentable {
    let text: String
    let size: Int

    final class Coordinator {
        var previous = ""
        var size = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.isVerticallyResizable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let cache = context.coordinator
        guard let storage = view.textStorage, cache.size != size || cache.previous != text else { return }
        let append = cache.size == size && text.utf8.starts(with: cache.previous.utf8)
        let start = append ? storage.length : 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let suffix = append ? (text as NSString).substring(from: start) : text
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start),
            with: NSAttributedString(string: suffix, attributes: [
                .font: NSFont.systemFont(ofSize: CGFloat(size)), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ]))
        cache.previous = text
        cache.size = size
        cache.height = 0
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = nsView.textContainer, let manager = nsView.layoutManager else { return nil }
        let cache = context.coordinator
        if cache.width != width {
            container.containerSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            cache.width = width
            cache.height = 0
        }
        if cache.height == 0 {
            manager.ensureLayout(for: container)
            cache.height = ceil(manager.usedRect(for: container).height)
        }
        return CGSize(width: width, height: cache.height)
    }
}
