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

enum ReplyPrompts {
    static let defaultInstruction = """
    Answer the sender's questions directly by a natural, authentic, concise, and accurate way, like a local resident would.
    """

    static let guardrails = """
    Answer the sender's questions rather than rewriting or summarizing their message. Use the incoming message's language unless the user requests another language. Output ONLY one ready-to-send reply.
    """
}
