import Foundation
import Observation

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

@Observable
@MainActor
final class RefinePromptStore {
    private(set) var instructions: [RefinePromptComponent: String] = [:]
    private let defaults: UserDefaults
    private let storageKey = "richer.refineInstructions.v2"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([RefinePromptComponent: String].self, from: data) {
            instructions = saved
        }
    }

    func instruction(for component: RefinePromptComponent) -> String {
        instructions[component] ?? DefaultPrompts.refineInstruction(for: component)
    }

    func setInstruction(_ text: String?, for component: RefinePromptComponent) {
        instructions[component] = text
        if let data = try? JSONEncoder().encode(instructions) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func template(for options: RefineOptions) -> PromptTemplate {
        DefaultPrompts.composedRefine(instructions: [instruction(for: .polish)] + options.components.map { instruction(for: $0) })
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
