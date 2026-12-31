import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage("richer.theme") private var theme = "system"
    @AppStorage("richer.accent") private var accent = AccentChoice.automatic
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    @AppStorage(AppAppearance.compactKey) private var compact = AppAppearance.compactByDefault
    @AppStorage(ChatText.sizeKey) private var size = ChatText.defaultSize
    @Environment(\.accessibilityReduceTransparency) private var reduced
    private var caption = CaptionStyle()

    var body: some View {
        Form {
            Section("Appearance") {
                HStack(spacing:8) {
                    ForEach(RicherPalette.allCases,id:\.self) { item in
                        Button { palette = item } label: {
                            VStack(spacing:5) {
                                HStack(spacing:0) {
                                    item.sidebar.frame(width:16)
                                    VStack(alignment:.leading,spacing:5) {
                                        Capsule().fill(Color(nsColor:item.paint.ink)).frame(width:24,height:3)
                                        Capsule().fill(Color(nsColor:item.paint.accent)).frame(height:6)
                                    }.padding(7)
                                }.frame(height:38).background(Color(nsColor:item.background))
                                .clipShape(.rect(cornerRadius:7))
                                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(palette == item ? Color.accentColor : Color.primary.opacity(0.15),lineWidth:palette == item ? 2 : 1))
                                Text(item.title).font(.caption).lineLimit(1)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(Text(item.title))
                        .accessibilityAddTraits(palette == item ? .isSelected : [])
                    }
                }.onChange(of:palette) { _, value in AppAppearance.recolor(value) }
                Picker("Mode",selection:$theme) {
                    Text("Follow System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }.pickerStyle(.segmented)
                    .onChange(of:theme) { _, value in AppAppearance.apply(value) }
                Picker("Accent color", selection:$accent) {
                    ForEach(AccentChoice.allCases,id:\.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                Toggle("Compact chat layout",isOn:$compact)
                Button("Restore appearance defaults") {
                    theme = "system"
                    accent = .automatic
                    palette = .porcelain
                    compact = AppAppearance.compactByDefault
                    size = ChatText.defaultSize
                }
                Stepper("Input and output text size · \(size) pt", value: $size, in: 13...22)
            }
            Section("Captions") {
                Toggle("Use the app’s appearance for captions", isOn: caption.$follows)
                if !caption.follows {
                    if reduced { Text("Reduce Transparency is enabled in macOS.").font(.caption).foregroundStyle(.secondary) }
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
        }.formStyle(.grouped).toggleStyle(SettingsSwitch())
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
