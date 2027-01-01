import SwiftUI
import UniformTypeIdentifiers

// Copy only visible message text on demand. Nothing here holds a chat or its media.
struct ChatExcerpt: Identifiable {
    struct Line: Identifiable {
        let id = UUID()
        let user: Bool
        var text: String
        var included: Bool
        var label: String { user ? String(localized:"You") : "Richer" }
    }
    let id = UUID()
    var lines: [Line] = []
    init(turns:[ChatSession.Turn], selected:UUID) {
        for turn in turns {
            if !turn.question.isEmpty {
                lines.append(Line(user:true,text:turn.question,included:false))
            }
            if !turn.answer.isEmpty {
                lines.append(Line(user:false,text:turn.answer,included:turn.id == selected))
            }
        }
    }
    var markdown:String {
        lines.filter(\.included).map { "## " + $0.label + "\n\n" + $0.text }.joined(separator:"\n\n")
    }
    var html:String {
        let rows = lines.filter(\.included).map { line in
            let text = line.text.replacingOccurrences(of:"&",with:"&amp;")
                .replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
            return "<article class=\"\(line.user ? "question" : "answer")\"><h2>\(line.label)</h2><div>\(text)</div></article>"
        }
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width, initial-scale=1"><title>Richer</title>
        <style>body{color-scheme:light dark;background:Canvas;color:CanvasText;max-width:46em;margin:auto;padding:4vw;font:16px/1.65 system-ui}
        article{margin:2em 0}h2{font-size:14px;opacity:.7}.question{border-left:3px solid #829bbb;padding-left:1em}
        div{white-space:pre-wrap;overflow-wrap:anywhere}</style></head><body>\(rows.joined(separator:"\n"))</body></html>
        """
    }
}

struct ShareConversation: View {
    @State var excerpt: ChatExcerpt
    @Environment(\.dismiss) private var dismiss
    @State private var editing:UUID?
    @State private var failed = false
    @State private var copied = false
    private var empty:Bool { !excerpt.lines.contains { $0.included && !$0.text.isEmpty } }

    var body:some View {
        let markdown = excerpt.markdown
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Text("Share conversation").font(.title2.bold())
                Spacer()
                Button("Select all") { select(true) }
                Button("Clear selection") { select(false) }
            }
            Text("Only checked text is shared. Review sensitive details before sharing. Edits apply to this copy only.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:12) {
                        ForEach($excerpt.lines) { $line in
                            VStack(alignment:.leading,spacing:6) {
                                HStack {
                                    Toggle(line.label,isOn:$line.included).toggleStyle(.checkbox).fontWeight(.medium)
                                    Spacer()
                                    Button(editing == line.id ? "Done" : "Edit") {
                                        editing = editing == line.id ? nil : line.id
                                    }.buttonStyle(.link)
                                }
                                if editing == line.id {
                                    TextEditor(text:$line.text).frame(minHeight:128)
                                        .overlay(RoundedRectangle(cornerRadius:5).stroke(.quaternary))
                                } else {
                                    Text(verbatim:line.text).textSelection(.enabled)
                                        .lineLimit(line.included ? nil : 2)
                                        .foregroundStyle(line.included ? Color.primary : .secondary)
                                }
                                Divider()
                            }.id(line.id)
                        }
                    }.padding(.trailing,6)
                }.onAppear {
                    if let first = excerpt.lines.first(where:\.included) { proxy.scrollTo(first.id,anchor:.top) }
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save HTML…") { save() }.disabled(empty)
                if !empty {
                    ShareLink(item:markdown) { Label("Share…",systemImage:"square.and.arrow.up") }
                }
                Button(copied ? "Copied" : "Copy Markdown") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(markdown,forType:.string)
                    failed = !copied
                }.disabled(empty).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:560,height:460).richerSurface()
        .onChange(of:markdown) { _,_ in copied = false }
        .alert("Could not export the conversation.",isPresented:$failed) { Button("OK") {} }
    }
    private func select(_ include:Bool) {
        for i in excerpt.lines.indices { excerpt.lines[i].included = include }
    }
    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Richer.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try excerpt.html.write(to:url,atomically:true,encoding:.utf8) }
        catch { failed = true }
    }
}

extension InputViewModel {
    func shareConversation(_ id:UUID) {
        guard !session.temporary, session.chat.turns.contains(where:{ $0.id == id }) else { return }
        shareDraft = ChatExcerpt(turns:session.chat.turns,selected:id)
    }
}
