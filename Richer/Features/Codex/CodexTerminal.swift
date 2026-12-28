import SwiftUI
import SwiftTerm

/// The interactive CLI owns its transcript. Never turn a draft into shell arguments.
struct CodexTerminalRequest: Identifiable {
    let id = UUID()
    let executable: URL
    let directory: URL
    let arguments: [String]
    let command: String
    let source: Material?

    @MainActor init(session: TaskSession, command: String) throws {
        guard let cli = CodexServer.executable else { throw TaskIssue("Install Codex CLI and run codex login.") }
        let execution = try CodexExecution(session:session, ephemeral:false)
        executable = cli
        directory = execution.directory
        source = session.materials.items.first { $0.directory != nil }
        if source == nil { try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true) }
        var args = ["-C",directory.path,"-a","on-request","-s",execution.write ? "workspace-write" : "read-only"]
        if let model = session.override?.defaultModel, !model.isEmpty { args.append("--model=" + model) }
        if source == nil, command != "/resume", let id = execution.resume, UUID(uuidString:id) != nil {
            args += ["resume",id]
        }
        arguments = args
        self.command = Self.safeDraft(command)
    }

    static func safeDraft(_ text: String) -> String {
        guard text.hasPrefix("/"), text.utf8.count <= 8192,
              !text.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return "" }
        return text
    }
}

private final class TerminalHandle {
    weak var view: LocalProcessTerminalView?
}

struct CodexTerminal: View {
    let request: CodexTerminalRequest
    @Environment(\.dismiss) private var dismiss
    @State private var handle = TerminalHandle()
    @State private var exited = false

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("Codex CLI",systemImage:"terminal").font(.headline)
                Text(verbatim:request.directory.lastPathComponent).foregroundStyle(.secondary)
                Spacer()
                if exited { Text("Disconnected") }
                else if !request.command.isEmpty {
                    Button {
                        guard let view = handle.view, view.process.running else { return }
                        view.window?.makeFirstResponder(view)
                        view.send(source:view,data:Array(request.command.utf8)[...])
                    } label: {
                        Label(request.command,systemImage:"text.insert").lineLimit(1).frame(maxWidth:230)
                    }.help("Insert command without submitting")
                }
                Button("Done") { dismiss() }
            }.padding(12)
            CodexPTY(request:request,handle:handle) { exited = true }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            Text("CLI history stays in Codex. Only the workspace is shared, not attached files.")
                .foregroundStyle(.secondary).font(.caption).padding(8)
        }.frame(width:760,height:530)
    }
}

private struct CodexPTY: NSViewRepresentable {
    let request: CodexTerminalRequest
    let handle: TerminalHandle
    let ended: () -> Void
    func makeCoordinator() -> Delegate { Delegate(ended) }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame:NSRect(x:0,y:0,width:760,height:450))
        view.terminalDelegate = context.coordinator
        view.processDelegate = context.coordinator
        handle.view = view
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window else { return }
            guard request.source == nil || request.source?.folder?.matches(request.directory) == true else { ended(); return }
            var env = CodexServer.environment
            env["TERM"] = "xterm-256color"
            env["LANG"] = "en_US.UTF-8"
            view.startProcess(executable:request.executable.path,args:request.arguments,
                              environment:env.map { "\($0.key)=\($0.value)" },currentDirectory:request.directory.path)
            window.makeFirstResponder(view)
        }
        return view
    }
    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {}
    static func dismantleNSView(_ view: LocalProcessTerminalView, coordinator: Delegate) {
        view.processDelegate = nil
        if view.process.running { view.terminate() }
    }

    final class Delegate: TerminalViewDelegate, LocalProcessTerminalViewDelegate {
        let ended: () -> Void
        init(_ ended: @escaping () -> Void) { self.ended = ended }
        func processTerminated(source: TerminalView, exitCode: Int32?) { DispatchQueue.main.async(execute:ended) }
        func send(source: TerminalView, data: ArraySlice<UInt8>) { (source as? LocalProcessTerminalView)?.send(source:source,data:data) }
        func sizeChanged(source: TerminalView,newCols:Int,newRows:Int) {
            (source as? LocalProcessTerminalView)?.sizeChanged(source:source,newCols:newCols,newRows:newRows)
        }
        func sizeChanged(source: LocalProcessTerminalView,newCols:Int,newRows:Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView,title:String) {}
        func setTerminalTitle(source: TerminalView,title:String) {}
        func hostCurrentDirectoryUpdate(source:TerminalView,directory:String?) {}
        func scrolled(source:TerminalView,position:Double) {}
        func rangeChanged(source:TerminalView,startY:Int,endY:Int) {}
        func requestOpenLink(source:TerminalView,link:String,params:[String:String]) {}
        func bell(source:TerminalView) {}
        func clipboardCopy(source:TerminalView,content:Data) {}
        func iTermContent(source:TerminalView,content:ArraySlice<UInt8>) {}
    }
}
