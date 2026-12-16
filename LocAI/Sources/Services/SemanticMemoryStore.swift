import Foundation

/// A small, private retrieval store for facts established in previous chats.
///
/// Entries never leave the device. The vectorizer intentionally has no model
/// dependency: it uses multilingual word and character features, so memory is
/// available even before an MLX model is loaded and works for every UI language.
@MainActor
final class SemanticMemoryStore {
    private static let maximumEntries = 200
    private let fileURL: URL
    private(set) var entries: [SemanticMemoryEntry]

    init(profileID: String = ChatProfile.defaultID, fileURL: URL? = nil, fileManager: FileManager = .default) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let directory = appSupport.appendingPathComponent("LocAI", isDirectory: true)
            let filename = profileID == ChatProfile.defaultID
                ? "semantic-memory.json"
                : "semantic-memory-\(profileID).json"
            self.fileURL = directory.appendingPathComponent(filename)
        }

        guard let data = try? Data(contentsOf: self.fileURL),
              let savedEntries = try? JSONDecoder().decode([SemanticMemoryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = savedEntries
    }

    /// Stores a completed exchange. Streaming/error placeholders are excluded
    /// by the caller, and each field is capped to keep retrieval lightweight.
    func remember(question: String, answer: String) {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty, !trimmedAnswer.isEmpty else { return }

        entries.append(SemanticMemoryEntry(
            question: String(trimmedQuestion.prefix(700)),
            answer: String(trimmedAnswer.prefix(1_400))
        ))
        trimToMaximumEntries()
        persist()
    }

    /// Adds extracted facts, merging repeated or closely related memories.
    /// Their frequency is used as a small ranking boost during retrieval.
    @discardableResult
    func rememberFacts(_ facts: [String]) -> Bool {
        let previousEntries = entries
        var didChange = false

        for rawFact in facts {
            let fact = rawFact
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-•*0123456789. )"))
            guard fact.count >= 12 else { continue }

            let factVector = SemanticMemoryVectorizer.vector(for: fact)
            let matchingIndex = entries.indices
                .filter { entries[$0].question == "Memory" }
                .map { index in
                    (index, SemanticMemoryVectorizer.similarity(
                        factVector,
                        SemanticMemoryVectorizer.vector(for: entries[index].answer)
                    ))
                }
                .filter { $0.1 >= 0.72 }
                .max { $0.1 < $1.1 }?.0

            if let matchingIndex {
                let existing = entries[matchingIndex]
                entries[matchingIndex] = SemanticMemoryEntry(
                    id: existing.id,
                    question: "Memory",
                    answer: String(fact.prefix(1_400)),
                    createdAt: existing.createdAt,
                    frequency: existing.frequency + 1
                )
            } else {
                entries.append(SemanticMemoryEntry(
                    question: "Memory",
                    answer: String(fact.prefix(1_400))
                ))
            }
            didChange = true
        }

        guard didChange else { return false }
        trimToMaximumEntries()
        guard persist() else {
            entries = previousEntries
            return false
        }
        return true
    }

    /// Returns the most relevant past exchanges, ranked by relevance and repetition.
    func relevantEntries(for query: String, limit: Int = 3) -> [SemanticMemoryEntry] {
        let queryVector = SemanticMemoryVectorizer.vector(for: query)
        guard !queryVector.isEmpty else { return [] }

        return entries
            .map { entry in
                let similarity = SemanticMemoryVectorizer.similarity(
                    queryVector,
                    SemanticMemoryVectorizer.vector(for: entry.searchableText)
                )
                let repetitionBoost = min(0.08, log2(Double(max(1, entry.frequency))) * 0.02)
                return (entry, similarity, similarity + repetitionBoost)
            }
            .filter { $0.1 >= 0.12 }
            .sorted {
                if $0.2 == $1.2 { return $0.0.frequency > $1.0.frequency }
                return $0.2 > $1.2
            }
            .prefix(limit)
            .map(\.0)
    }

    @discardableResult
    func clear() -> Bool {
        let previousEntries = entries
        entries.removeAll()
        guard persist() else {
            entries = previousEntries
            return false
        }
        return true
    }

    static func delete(profileID: String) {
        guard profileID != ChatProfile.defaultID else { return }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let fileURL = appSupport.appendingPathComponent("LocAI/semantic-memory-\(profileID).json")
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func trimToMaximumEntries() {
        if entries.count > Self.maximumEntries {
            entries.removeFirst(entries.count - Self.maximumEntries)
        }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
            return true
        } catch {
            // Memory is an enhancement; a storage failure must never interrupt chat.
            return false
        }
    }
}

struct SemanticMemoryEntry: Codable, Identifiable {
    let id: UUID
    let question: String
    let answer: String
    let createdAt: Date
    var frequency: Int

    init(
        id: UUID = UUID(),
        question: String,
        answer: String,
        createdAt: Date = .now,
        frequency: Int = 1
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.createdAt = createdAt
        self.frequency = max(1, frequency)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case question
        case answer
        case createdAt
        case frequency
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        question = try values.decode(String.self, forKey: .question)
        answer = try values.decode(String.self, forKey: .answer)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        frequency = max(1, try values.decodeIfPresent(Int.self, forKey: .frequency) ?? 1)
    }

    var searchableText: String { "\(question) \(answer)" }
}

private enum SemanticMemoryVectorizer {
    /// A sparse multilingual vector. Word features capture concepts; character
    /// trigrams keep matches useful across inflected forms and short phrases.
    static func vector(for text: String) -> [String: Double] {
        let normalized = text.folding(options: .caseInsensitive, locale: .current)
        let words = normalized.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
        var features: [String: Double] = [:]

        for word in words {
            features["w:\(word)", default: 0] += 1.0
            let padded = "^\(word)$"
            let characters = Array(padded)
            guard characters.count >= 3 else { continue }
            for index in 0...(characters.count - 3) {
                features["c:\(String(characters[index..<(index + 3)]))", default: 0] += 0.35
            }
        }

        let magnitude = sqrt(features.values.reduce(0) { $0 + $1 * $1 })
        guard magnitude > 0 else { return [:] }
        return features.mapValues { $0 / magnitude }
    }

    static func similarity(_ left: [String: Double], _ right: [String: Double]) -> Double {
        let smaller = left.count < right.count ? left : right
        let larger = left.count < right.count ? right : left
        return smaller.reduce(0) { partial, feature in
            partial + feature.value * (larger[feature.key] ?? 0)
        }
    }
}
