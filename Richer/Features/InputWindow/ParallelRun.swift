import SwiftData
import SwiftUI

/// Scoped to one run, so file text can share Swift string storage across requests.
@MainActor final class SharedMaterialText {
    private var revision: UUID?
    private var text = ""
    private(set) var reference = ""
    func payload(_ materials: Materials) -> String {
        if revision != materials.revision {
            revision = materials.revision
            text = materials.items.map(\.payload).joined(separator: "\n\n")
            reference = "Reference material:\n" + text
        }
        return text
    }
}

@MainActor @Observable
final class RunLane: Identifiable {
    nonisolated let id = UUID()
    let session: TaskSession
    let model: ProviderConfig
    var expanded = true
    var queued = false
    var request: TaskPlan?

    init(source: TaskSession, skill: Skill, model: ProviderConfig) {
        self.model = model
        session = TaskSession(materials: source.materials)
        let key = HistoryWriter.destination(model).base64EncodedString() + ":" + skill.id + ":" + model.defaultModel
        session.fork(from: source, key: key, provider: model, skill: skill)
    }
}

struct RunBatch: Identifiable {
    let id = UUID()
    let entries: [(RunLane, TaskPlan)]
}

extension ProviderConfig {
    func matchesModel(_ other: Self) -> Bool { id == other.id && defaultModel == other.defaultModel }
}

extension InputViewModel {
    var parallel: Bool { !extraSkills.isEmpty || !extraModels.isEmpty }
    var parallelBusy: Bool { !waiting.isEmpty || lanes.contains { $0.session.running } }
    var runCount: Int { (1 + extraSkills.count) * (1 + extraModels.count) }
    var selectedSkills: [Skill] { [session.routing.automatic ? .automatic : session.skill] + extraSkills }
    var selectedModels: [ProviderConfig] {
        (session.provider(providerStore).map { [$0] } ?? []) + extraModels
    }

    func toggleSkill(_ skill: Skill) {
        guard !parallelBusy else { return }
        guard multipleSkills, skill.id != "dictionary", skill.id != Skill.automatic.id else {
            select(skill)
            return
        }
        clearLanes()
        if session.routing.pluginID != nil || session.routing.automatic || session.skill.id == "dictionary" {
            session.skill = skill
            session.routing = TaskRouting()
        } else if session.skill.id == skill.id {
            guard !extraSkills.isEmpty else { return }
            session.skill = extraSkills.removeFirst()
        } else if let index = extraSkills.firstIndex(where: { $0.id == skill.id }) {
            extraSkills.remove(at: index)
        } else {
            // Keep the visible model fixed even when a skill has a preferred provider.
            if session.override == nil { session.override = session.provider(providerStore) }
            extraSkills.append(skill)
        }
        session.selectContextForSkill()
        session.retry = nil
        session.pending = nil
    }

    func clearModels() {
        multipleModels = false
        extraModels.removeAll()
        clearLanes()
    }

    func chooseModel(_ model: ProviderConfig) {
        guard !parallelBusy else { return }
        clearLanes()
        session.retry = nil
        session.pending = nil
        if session.override?.kind != model.kind { session.codexOptions = CodexOptions() }
        guard multipleModels, let primary = session.provider(providerStore) else {
            session.override = model
            return
        }
        if primary.matchesModel(model) {
            if !extraModels.isEmpty { session.override = extraModels.removeFirst() }
        } else if let index = extraModels.firstIndex(where: { $0.matchesModel(model) }) {
            extraModels.remove(at: index)
        } else {
            session.override = primary
            extraModels.append(model)
        }
    }

    func continueWith(_ lane: RunLane) {
        guard !parallelBusy else { return }
        select(lane.session.skill)
        session.routing.pluginID = lane.session.routing.pluginID
        clearModels()
        session.override = lane.model
        session.focus(lane.session)
    }

    func clearLanes() {
        cancelAll()
        lanes.removeAll()
    }

    func cancelAll() {
        waiting.removeAll()
        for lane in lanes {
            if lane.queued { lane.session.status = "Stopped" }
            lane.queued = false
            lane.session.finished = nil
            lane.session.stop()
        }
    }

    func prepareLanes(submitted:String? = nil) -> RunBatch? {
        guard parallel, !parallelBusy, !session.running, !session.savingTemporary else { return nil }
        let models = selectedModels.map { model in
            guard var current = providerStore.providers.first(where: { $0.id == model.id }) else { return model }
            current.defaultModel = model.defaultModel
            return current
        }
        guard models.count == extraModels.count + 1 else {
            session.error = String(localized: "Choose a connection first.")
            return nil
        }
        let sharedText = session.materials.items.isEmpty ? nil : SharedMaterialText()
        var next: [RunLane] = []
        var entries: [(RunLane, TaskPlan)] = []
        for skill in selectedSkills {
            for model in models {
                let lane = RunLane(source: session, skill: skill, model: model)
                lane.session.sharedText = sharedText
                lane.session.routing.pluginID = session.routing.pluginID
                if skill.id == Skill.automatic.id {
                    lane.session.skill = .free
                    lane.session.routing = TaskRouting(automatic: true)
                }
                next.append(lane)
                do {
                    let plan = try lane.session.makePlan(self, submitted:submitted)
                    entries.append((lane, plan))
                } catch {
                    lane.session.error = error.localizedDescription
                }
            }
        }
        if submitted != nil {
            guard entries.count == runCount,
                  entries.allSatisfy({ !$0.0.session.requiresReview($0.1) }) else { return nil }
        }
        lanes = next
        return entries.isEmpty ? nil : RunBatch(entries: entries)
    }

    func execute(_ batch: RunBatch, context: ModelContext, consume: Bool = true) {
        let initial = batch.entries.first?.0.request == nil
        for (lane, plan) in batch.entries where lanes.contains(where: { $0 === lane }) {
            guard !lane.queued && !lane.session.running else { continue }
            lane.queued = true
            lane.request = plan
            lane.expanded = true
            waiting.append((lane, plan))
        }
        drain(context)
        if initial && parallelBusy {
            session.beginNextDraft()
            session.codexOptions.writableFolder = nil
        }
        if consume, initial, parallelBusy, let plan = batch.entries.first?.1 { consumeDraft(plan) }
    }

    // Completion-driven backpressure. No polling or worker per waiting combination.
    func drain(_ context: ModelContext) {
        while !waiting.isEmpty && lanes.lazy.filter({ $0.session.running }).prefix(3).count < 3 {
            let (lane, plan) = waiting.removeFirst()
            lane.queued = false
            lane.session.finished = { [weak self] in
                self?.drain(context)
                self?.advanceQueue(context)
            }
            lane.session.run(plan, store: providerStore, context: context)
        }
    }

    func stop(_ lane: RunLane, context: ModelContext) {
        waiting.removeAll { $0.0 === lane }
        if lane.queued { lane.session.status = "Stopped" }
        lane.queued = false
        lane.session.stop()
        drain(context)
    }
}
