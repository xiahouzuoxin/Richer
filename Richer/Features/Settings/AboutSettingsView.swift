import SwiftUI

struct AboutSettingsView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit().frame(width: 104, height: 104)
                .accessibilityHidden(true)
            Text(verbatim: "Richer").font(.largeTitle.bold()).padding(.top, 8)
            if let version, let build {
                Text("Version \(version) (\(build))")
                    .foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 4)
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString("Richer \(version) (\(build))", forType: .string)
                } label: {
                    Label(copied ? "Copied" : "Copy version", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .padding(.top, 16)
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .milliseconds(1400)); copied = false } catch {}
                }
            }
            HStack(spacing: 18) {
                Link("View on GitHub", destination: URL(string: "https://github.com/xiahouzuoxin/Richer")!)
                Link("Report an issue", destination: URL(string: "https://github.com/xiahouzuoxin/Richer/issues")!)
            }
            .padding(.top, 32)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
