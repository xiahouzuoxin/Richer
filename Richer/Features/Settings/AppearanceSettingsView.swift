import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage("richer.theme") private var theme = "system"
    @AppStorage("richer.accent") private var accent = AccentChoice.automatic
    @AppStorage(RicherPalette.key) private var palette = RicherPalette.porcelain
    @AppStorage(ChatGlass.key) private var glass = true
    @AppStorage(AppAppearance.compactKey) private var compact = AppAppearance.compactByDefault
    @AppStorage(InterfaceSize.key) private var interface = InterfaceSize.standard
    @AppStorage(ChatText.sizeKey) private var customSize: Int?
    private var size: Int { interface.chatSize(customSize) }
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
                                    item.navigation.frame(width:18)
                                    VStack(alignment:.leading,spacing:5) {
                                        Capsule().fill(Color(nsColor:item.paint.accent)).frame(width:24,height:5).frame(maxWidth:.infinity,alignment:.trailing)
                                        Capsule().fill(Color(nsColor:item.paint.ink)).frame(width:32,height:3)
                                        RoundedRectangle(cornerRadius:item.corner/4).fill(item.editor).frame(height:9)
                                            .overlay(RoundedRectangle(cornerRadius:item.corner/4).stroke(Color(nsColor:item.paint.accent).opacity(0.6)))
                                    }.padding(7)
                                }.frame(height:46).background(Color(nsColor:item.background))
                                .clipShape(.rect(cornerRadius:7))
                                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(palette == item ? Color.accentColor : Color.primary.opacity(0.15),lineWidth:palette == item ? 2 : 1))
                                Text(item.title).interfaceFont(.caption).lineLimit(1)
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
                Toggle(isOn:$glass) {
                    VStack(alignment:.leading,spacing:2) {
                        Text("Glass effect")
                        Text("Softens the background of active sidebars and floating windows. Linen stays solid.")
                            .interfaceFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }.onChange(of:glass) { _,_ in AppAppearance.refresh() }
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
                    glass = true
                    compact = AppAppearance.compactByDefault
                    interface = .standard
                    customSize = nil
                }
            }
            Section("Typography") {
                Picker("Interface size", selection: Binding(get: { interface }, set: { preset in
                    interface = preset
                    customSize = nil
                })) {
                    Text("Small").tag(InterfaceSize.small)
                    Text("Standard").tag(InterfaceSize.standard)
                    Text("Large").tag(InterfaceSize.large)
                }.pickerStyle(.segmented)
                LabeledContent("Chat text size") {
                    HStack(spacing: 8) {
                        Text("\(size) pt").monospacedDigit()
                        Stepper("Chat text size", value: Binding(get: { size }, set: { customSize = $0 }), in: ChatText.range)
                            .labelsHidden().accessibilityValue("\(size) pt")
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Today").font(interface.sectionTitle).foregroundStyle(.secondary)
                    Text("Your messages and replies appear at this size.")
                        .font(.system(size: CGFloat(size)))
                }.padding(.vertical, 5)
            }
            Section("Captions") {
                Toggle("Use the app’s appearance for captions", isOn: caption.$follows)
                if !caption.follows {
                    if reduced { Text("Reduce Transparency is enabled in macOS.").interfaceFont(.caption).foregroundStyle(.secondary) }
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
