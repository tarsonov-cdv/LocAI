import Foundation
import Observation

@MainActor
@Observable
final class ProfileManager {
    private(set) var profiles: [ChatProfile]
    private(set) var activeProfileID: String
    private let profilesFileURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocAI", isDirectory: true)
        profilesFileURL = appSupport.appendingPathComponent("profiles.json")

        let savedProfiles = (try? Data(contentsOf: profilesFileURL))
            .flatMap { try? JSONDecoder().decode([ChatProfile].self, from: $0) } ?? []
        let loadedProfiles = savedProfiles.isEmpty ? [ChatProfile.defaultProfile] : savedProfiles
        let savedActiveID = UserDefaults.standard.string(forKey: "activeChatProfileID")
        let loadedActiveID = loadedProfiles.first(where: { $0.id == savedActiveID })?.id ?? loadedProfiles[0].id
        profiles = loadedProfiles
        activeProfileID = loadedActiveID
    }

    var activeProfile: ChatProfile {
        profiles.first(where: { $0.id == activeProfileID }) ?? .defaultProfile
    }

    @discardableResult
    func activate(_ id: String) -> ChatProfile? {
        guard let profile = profiles.first(where: { $0.id == id }) else { return nil }
        activeProfileID = id
        UserDefaults.standard.set(id, forKey: "activeChatProfileID")
        persist()
        return profile
    }

    func create(systemPrompt: String) -> ChatProfile {
        let profile = ChatProfile(id: UUID().uuidString, name: "New Profile", modelPath: nil, systemPrompt: systemPrompt)
        profiles.append(profile)
        persist()
        return profile
    }

    func delete(_ id: String) {
        profiles.removeAll { $0.id == id }
        persist()
    }

    func renameActive(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        profiles[index].name = trimmed
        persist()
    }

    func updateActivePrompt(_ prompt: String) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        profiles[index].systemPrompt = prompt
        persist()
    }

    func updateActiveModelPath(_ path: String) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        profiles[index].modelPath = path
        persist()
    }

    func persist() {
        do {
            try FileManager.default.createDirectory(at: profilesFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(profiles).write(to: profilesFileURL, options: .atomic)
            UserDefaults.standard.set(activeProfileID, forKey: "activeChatProfileID")
        } catch {
            // Profiles remain usable for this session if storage is unavailable.
        }
    }
}
