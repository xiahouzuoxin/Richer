import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage("richer.theme") private var theme = "system"
    @AppStorage("richer.transparency") private var transparency = 0.8
    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize
    @Environment(\.accessibilityReduceTransparency) private var reduced
    private var caption = CaptionStyle()

    var body: some View {
        Form {
            Section("Appearance") {
                LabeledContent("Theme") {
                    HStack(spacing: 2) {
                        ForEach(["system", "light", "dark"], id: \.self) { value in
                            let label: LocalizedStringKey = value == "system" ? "Follow System" : value == "light" ? "Light" : "Dark"
                            Button { theme = value } label: {
                                Text(label).frame(minWidth: 58).padding(.horizontal, 6).frame(height: 24)
                                    .foregroundStyle(theme == value ? Color.white : .primary)
                                    .background(theme == value ? Color.blue : .clear, in: .rect(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(theme == value ? .isSelected : [])
                        }
                    }.padding(2).background(.quaternary, in: .rect(cornerRadius: 8))
                        .onChange(of: theme) { _, value in AppAppearance.apply(value) }
                }
                LabeledContent("Background transparency") {
                    Slider(value: $transparency, in: 0...1, step: 0.05)
                        .frame(maxWidth: 180).disabled(reduced).accessibilityLabel("Background transparency")
                    Text((reduced ? 0 : transparency).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                if reduced { Text("Reduce Transparency is enabled in macOS.").font(.caption).foregroundStyle(.secondary) }
                Stepper("Input and output text size · \(size) pt", value: $size, in: 13...22)
            }
            Section("Captions") {
                Toggle("Use the app’s appearance for captions", isOn: caption.$follows)
                if !caption.follows {
                    LabeledContent("Background transparency") {
                        Slider(value: caption.$amount, in: 0...1, step: 0.05)
                            .frame(maxWidth: 180).disabled(reduced).accessibilityLabel("Background transparency")
                        Text((reduced ? 0 : caption.amount).formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                    ColorPicker("Background color", selection: CaptionStyle.binding(caption.$background), supportsOpacity: false)
                    ColorPicker("Text color", selection: CaptionStyle.binding(caption.$text), supportsOpacity: false)
                    Stepper("Caption size · \(caption.size) pt", value: caption.$size, in: 14...26)
                    Button("Reset caption colors") { caption.background = 0x152030; caption.text = 0xFFFFFF }
                }
                Text("Live caption preview")
                    .font(.system(size: caption.fontSize, weight: .medium))
                    .foregroundStyle(caption.foreground)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(caption.surface).clipShape(.rect(cornerRadius: 12))
            }
        }.formStyle(.grouped).toggleStyle(SettingsSwitch()).tint(.blue)
    }
}

struct CaptionStyle: DynamicProperty {
    @AppStorage("richer.caption.follows") var follows = true
    @AppStorage("richer.caption.transparency") var amount = 0.25
    @AppStorage("richer.caption.background") var background = 0x152030
    @AppStorage("richer.caption.text") var text = 0xFFFFFF

    @AppStorage("richer.caption.size") var size = 19
    var fontSize: CGFloat { follows ? 19 : CGFloat(size) }
    var foreground: Color { follows ? .primary : Self.color(text) }
    var surface: RicherSurface {
        RicherSurface(tint: follows ? nil : Self.color(background), override: follows ? nil : amount)
    }

    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static func binding(_ rgb: Binding<Int>) -> Binding<Color> {
        Binding(get: { color(rgb.wrappedValue) }, set: { value in
            guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
            func byte(_ v: CGFloat) -> Int { min(255, max(0, Int((v * 255).rounded()))) }
            rgb.wrappedValue = (byte(c.redComponent) << 16) | (byte(c.greenComponent) << 8) | byte(c.blueComponent)
        })
    }
}
