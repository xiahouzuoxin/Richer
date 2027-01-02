import SwiftUI

enum STTLocaleOption: CaseIterable, Identifiable {
    static func defaultCode(for locale:Locale = .current) -> String {
        let base = locale.language.languageCode?.identifier ?? "en"
        switch base {
        case "zh":
            return (locale.language.script?.identifier == "Hant") ? "zh-TW" : "zh-CN"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "es": return "es-ES"
        case "fr": return "fr-FR"
        case "de": return "de-DE"
        case "it": return "it-IT"
        case "ru": return "ru-RU"
        case "pt": return "pt-BR"
        default: return "en-US"
        }
    }

    case enUS, zhCN, zhTW, jaJP, koKR, esES, frFR, deDE

    var id: String { code }
    var code: String {
        switch self {
        case .enUS: "en-US"
        case .zhCN: "zh-CN"
        case .zhTW: "zh-TW"
        case .jaJP: "ja-JP"
        case .koKR: "ko-KR"
        case .esES: "es-ES"
        case .frFR: "fr-FR"
        case .deDE: "de-DE"
        }
    }
    var label: String {
        switch self {
        case .enUS: "English"
        case .zhCN: "简体中文"
        case .zhTW: "繁體中文"
        case .jaJP: "日本語"
        case .koKR: "한국어"
        case .esES: "Español"
        case .frFR: "Français"
        case .deDE: "Deutsch"
        }
    }
}

struct SpeechInputMenu: View {
    @Binding var language:String
    @Binding var deviceUID:String?
    let recording:Bool
    var tint:Color = .secondary
    var height:CGFloat = 26

    var body: some View {
        WindowMenu {
            Section("Language") {
                ForEach(STTLocaleOption.allCases) { option in
                    Button {
                        language = option.code
                    } label: {
                        if language == option.code {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }
            Section("Microphone") {
                Button {
                    deviceUID = nil
                } label: {
                    if deviceUID == nil {
                        Label("System default", systemImage: "checkmark")
                    } else {
                        Text("System default")
                    }
                }
                ForEach(AudioDeviceList.availableMicrophones()) { device in
                    Button {
                        deviceUID = device.uniqueID
                    } label: {
                        if deviceUID == device.uniqueID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 12, height: height)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(recording)
        .help("Dictation language & microphone")
    }
}
