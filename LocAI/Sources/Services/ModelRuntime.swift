import Foundation
import Observation

@MainActor
@Observable
final class ModelRuntime {
    var backend: ChatBackend?
    var loadedModelPath: URL?
    var loadedModelLabel = ""
    var loadedBackendKind: Backend?
    var contextLength: Int?
    var loadedAdapter: LoRAAdapter?
    var loadedAdapterName: String?
    var adapterNotice: String?
    var isLoadingModel = false
    var loadError: String?
    var loadErrorModelPath: URL?

    func effectiveSystemPrompt(settings: AppSettings) -> String {
        if let adapterPrompt = loadedAdapter?.metadata.systemPrompt,
           !adapterPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return adapterPrompt
        }
        return settings.systemPrompt
    }

    @discardableResult
    func load(_ model: LocalModel, settings: AppSettings) async -> Bool {
        isLoadingModel = true
        loadError = nil
        loadErrorModelPath = nil
        adapterNotice = nil

        var adapter: LoRAAdapter?
        if model.backend == .mlx,
           let adapterID = settings.activeAdapterID,
           let candidate = ModelManager.shared.localAdapters.first(where: { $0.id == adapterID }) {
            if candidate.isCompatible(with: model.path) {
                adapter = candidate
            } else {
                adapterNotice = Loc.t("adapter_mismatch", lang: settings.languageCode, candidate.displayName, candidate.metadata.baseModel)
            }
        }

        unload()
        let newBackend = ChatBackendFactory.make(model.backend)
        do {
            let config = try await newBackend.load(
                path: model.path,
                budgetGB: settings.budgetGB,
                forceSwap: settings.forceSwap,
                contextLengthOverride: settings.contextLengthOverride,
                adapter: adapter
            )
            backend = newBackend
            loadedModelPath = model.path
            loadedBackendKind = model.backend
            contextLength = config.contextLength
            loadedAdapter = adapter
            loadedAdapterName = adapter?.displayName
            let swapNote = config.forceSwap ? " (forced swap)" : ""
            let adapterNote = adapter.map { " + LoRA \($0.displayName)" } ?? ""
            loadedModelLabel = "\(model.displayName) [\(model.backend.rawValue)]\(swapNote)\(adapterNote)"
            isLoadingModel = false
            return true
        } catch {
            newBackend.unload()
            loadError = error.localizedDescription
            loadErrorModelPath = model.path
            isLoadingModel = false
            return false
        }
    }

    func unload() {
        backend?.unload()
        backend = nil
        loadedModelPath = nil
        loadedBackendKind = nil
        contextLength = nil
        loadedModelLabel = ""
        loadedAdapter = nil
        loadedAdapterName = nil
    }
}
