import Foundation

struct ChatProfile: Codable, Identifiable, Equatable {
    static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var id: UUID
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
