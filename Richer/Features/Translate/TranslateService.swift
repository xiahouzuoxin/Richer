import Foundation
import NaturalLanguage

struct TranslateService {
    let primaryTarget: String
    let secondaryTarget: String

    /// Resolve the target language considering explicit overrides.
    /// `targetOverride` of nil means "auto" (use primary/secondary fallback against detected source).
    /// `sourceOverride` of nil means "auto-detect from text". When provided it bypasses NL detection.
    func resolveTargetLanguage(for text: String, targetOverride: String?, sourceOverride: String? = nil) -> String {
        if let targetOverride { return targetOverride }
        let detected: String? = sourceOverride ?? LanguageDetector.detect(text)?.rawValue
        guard let detected else {
            return primaryTarget
        }
        // Compare on the base code so Vision-style "zh-Hans" / "zh-Hant" both match a
        // bare "zh" target. Otherwise Chinese input with primary="zh" loops back to "zh"
        // (translating Chinese to Chinese — the bug this guard fixes).
        let detectedBase = LanguageDetector.baseLanguageCode(detected)
        let primaryBase = LanguageDetector.baseLanguageCode(primaryTarget)
        let secondaryBase = LanguageDetector.baseLanguageCode(secondaryTarget)

        if detectedBase == primaryBase {
            return secondaryTarget
        }
        if detectedBase == secondaryBase {
            return primaryTarget
        }
        return primaryTarget
    }
}
