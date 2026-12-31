import Foundation

enum DefaultPrompts {
    static func refineInstruction(for component: RefinePromptComponent) -> String {
        switch component {
        case .polish:
            "Correct grammar, spelling, and punctuation errors. Improve clarity, natural phrasing, and flow. Preserve the author's tone and approximately the original length unless an adjustment below explicitly changes them."
        case .professional:
            "Use a professional, natural, courteous tone suitable for work. Avoid unnecessarily formal, stiff, or inflated language."
        case .casual:
            "Use a relaxed, friendly, conversational tone. Avoid adding slang, emojis, or familiarity that the context does not support."
        case .expand:
            "Expand the text with fuller explanations, smoother transitions, and clearer phrasing of ideas already present. Preserve the author's meaning and tone. Do not invent facts, examples presented as real, numbers, personal experiences, or commitments."
        case .concise:
            "Shorten the text by removing redundancy and tightening phrasing. Preserve all essential facts, qualifications, requests, and commitments."
        }
    }
}
