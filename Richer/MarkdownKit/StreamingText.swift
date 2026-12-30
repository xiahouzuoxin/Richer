import SwiftUI

/// Keep TextKit's layout for completed paragraphs while new tokens arrive.
struct StreamingText: NSViewRepresentable {
    let text: String
    let size: Int
    var code = false

    final class Coordinator {
        var attributes: [NSAttributedString.Key:Any] = [:]
        var previous = ""
        var size = 0
        var code = false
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
        guard let storage = view.textStorage else { return }
        let offset = cache.previous.utf8.count
        let append = cache.code == code && cache.size == size && text.hasBytePrefix(cache.previous)
        if append && offset == text.utf8.count { return }
        let start = append ? storage.length : 0
        // Decode only the new UTF-8 suffix. Bridging the full transcript to
        // NSString for each update transcodes the entire prefix to UTF-16.
        let suffix = append ? String(decoding:text.utf8.dropFirst(offset),as:UTF8.self) : text
        if cache.code != code || cache.size != size || cache.attributes.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            cache.code = code
            let font = code ? NSFont.monospacedSystemFont(ofSize:CGFloat(size),weight:.regular) : NSFont.systemFont(ofSize:CGFloat(size))
            cache.attributes = [.font:font,.foregroundColor:NSColor.labelColor,
                                .paragraphStyle:paragraph]
        }
        storage.replaceCharacters(in:NSRange(location:start,length:storage.length-start),
                                  with:NSAttributedString(string:suffix,attributes:cache.attributes))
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
