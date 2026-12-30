import AppKit
import SwiftUI
import XCTest
@testable import RicherMarkdown

final class PresentationTests: XCTestCase {
    @MainActor func testHiddenLiveEditorAndTable() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:700),
                              styleMask:.borderless,backing:.buffered,defer:false)
        let view = NSHostingView(rootView:RicherMarkdown("",streaming:true))
        window.contentView = view
        let text = "## Report\n\n| Name | Count |\n|---|---:|\n" + String(repeating:"| sample | 42 |\n",count:8) + "\n"
        func texts(_ root:NSView) -> [NSTextView] {
            if let text = root as? NSTextView { return [text] }
            return root.subviews.flatMap(texts)
        }
        func update(_ value:String,live:Bool = true) async throws {
            view.rootView = RicherMarkdown(value,streaming:live)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(80))
            view.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.isVisible)
        }
        let opening = text + "```swift\n"
        try await update(opening+"l")
        let first = try XCTUnwrap(texts(view).first { $0.string == "l" })
        XCTAssertTrue(first.isSelectable)
        let body = "let title = \"标题🙂\""
        try await update(opening+body)
        XCTAssertTrue(texts(view).contains { $0 === first && $0.string == body })
        let sheet = try XCTUnwrap(texts(view).first { $0.string.contains("sample") })
        XCTAssertTrue(sheet.isSelectable)
        XCTAssertFalse(sheet.isEditable)
        let message = opening + body + "\n```\nMore"
        try await update(message)
        XCTAssertTrue(texts(view).contains { $0 === sheet })
        XCTAssertFalse(texts(view).contains { $0 === first })
        try await update(message,live:false)
        XCTAssertTrue(texts(view).contains { $0.string.contains("sample") })
        window.contentView = nil
    }
}
