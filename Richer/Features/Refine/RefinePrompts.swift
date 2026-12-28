import Foundation

enum RefinePromptComponent: String, CaseIterable, Identifiable, Codable {
    case polish, professional, casual, concise, expand
    var id: Self { self }
    var label: String {
        switch self {
        case .polish: String(localized: "Base: Polish")
        case .professional: String(localized: "Tone: Professional")
        case .casual: String(localized: "Tone: Casual")
        case .concise: String(localized: "Length: Concise")
        case .expand: String(localized: "Length: Expand")
        }
    }
}

extension RefineOptions {
    var components: [RefinePromptComponent] {
        var components: [RefinePromptComponent] = []
        if tone == .professional { components.append(.professional) }
        if tone == .casual { components.append(.casual) }
        if length == .concise { components.append(.concise) }
        if length == .expand { components.append(.expand) }
        return components
    }
}
