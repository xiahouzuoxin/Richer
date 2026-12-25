import SwiftUI

struct LanguagePickers: View {
    @Binding var source: String?
    @Binding var target: String?

    var body: some View {
        HStack(spacing: 6) {
            language("Auto-detect", $source)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
            language("Auto", $target)
        }
    }

    private func language(_ title: LocalizedStringKey, _ selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text(title).tag(nil as String?)
            ForEach(["en", "zh", "ja", "ko", "es", "fr", "de", "pt", "ru", "it"], id: \.self) { code in
                Text(LanguageDetector.displayName(for: code)).tag(Optional(code))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(minWidth: 90, maxWidth: .infinity)
    }
}

enum DictationLanguage {
    static let codes = ["en-US", "zh-CN", "zh-TW", "ja-JP", "ko-KR", "es-ES", "fr-FR", "de-DE", "it-IT", "ru-RU", "pt-BR"]

    static var preferred: String {
        let language = Locale.current.language
        let code = language.languageCode?.identifier ?? "en"
        if code == "zh", language.script?.identifier == "Hant" { return "zh-TW" }
        return codes.first { $0.hasPrefix(code + "-") } ?? "en-US"
    }
}

struct DictationMenu: View {
    @Binding var locale: String
    @Binding var device: String?

    var body: some View {
        Menu {
            Picker("Language", selection: $locale) {
                ForEach(DictationLanguage.codes, id: \.self) { code in
                    Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                }
            }
            .pickerStyle(.inline)
            Picker("Microphone", selection: $device) {
                Text("System default").tag(nil as String?)
                ForEach(AudioDeviceList.availableMicrophones()) { mic in
                    Text(mic.name).tag(Optional(mic.uniqueID))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12, height: 22)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Dictation language & microphone")
    }
}
