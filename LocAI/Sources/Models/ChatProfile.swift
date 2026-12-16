import Foundation

struct ChatProfile: Codable, Identifiable, Equatable {
    nonisolated static let defaultID = "default"

    var id: String
    var name: String
    var modelPath: String?
    var systemPrompt: String

    static let defaultProfile = ChatProfile(
        id: defaultID,
        name: "Default",
        modelPath: nil,
        systemPrompt: "Answer briefly and informally, as in personal correspondence."
    )
}
