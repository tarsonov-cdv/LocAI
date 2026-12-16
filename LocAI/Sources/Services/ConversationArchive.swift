import Foundation

/// Stores archived chat pages on disk so old transcript text does not stay in RAM.
final class ConversationArchive {
    private struct Chunk {
        let sequence: Int
        let url: URL
        let startIndex: Int
        let messageCount: Int
    }

    private let directoryURL: URL
    private let fileManager: FileManager
    private var chunks: [Chunk] = []

    var messageCount: Int {
        chunks.last.map { $0.startIndex + $0.messageCount } ?? 0
    }

    init(profileID: String, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let safeProfileID = profileID.replacingOccurrences(of: "/", with: "_")
        directoryURL = appSupport
            .appendingPathComponent("LocAI/Conversations", isDirectory: true)
            .appendingPathComponent(safeProfileID, isDirectory: true)
        loadIndex()
    }

    /// Writes each archived batch as one atomic JSON file.
    @discardableResult
    func append(_ messages: [ChatMessage]) -> Bool {
        guard !messages.isEmpty else { return true }

        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let sequence = (chunks.last?.sequence ?? 0) + 1
            let filename = String(format: "chunk-%08d-%d.json", sequence, messages.count)
            let fileURL = directoryURL.appendingPathComponent(filename)
            let encoder = JSONEncoder()
            let data = try encoder.encode(messages)
            try data.write(to: fileURL, options: .atomic)

            chunks.append(Chunk(
                sequence: sequence,
                url: fileURL,
                startIndex: messageCount,
                messageCount: messages.count
            ))
            return true
        } catch {
            return false
        }
    }

    /// Loads at most one page from disk, ordered from oldest to newest.
    func page(endingBefore requestedEndIndex: Int, limit: Int = 40) -> [ChatMessage] {
        let endIndex = min(max(0, requestedEndIndex), messageCount)
        let startIndex = max(0, endIndex - max(1, limit))
        guard startIndex < endIndex else { return [] }

        var page: [ChatMessage] = []
        for chunk in chunks {
            let chunkEnd = chunk.startIndex + chunk.messageCount
            let overlapStart = max(startIndex, chunk.startIndex)
            let overlapEnd = min(endIndex, chunkEnd)
            guard overlapStart < overlapEnd,
                  let data = try? Data(contentsOf: chunk.url),
                  let messages = try? JSONDecoder().decode([ChatMessage].self, from: data) else {
                continue
            }
            let localStart = overlapStart - chunk.startIndex
            let localEnd = overlapEnd - chunk.startIndex
            page.append(contentsOf: messages[localStart..<localEnd])
        }
        return page
    }

    @discardableResult
    func clear() -> Bool {
        do {
            if fileManager.fileExists(atPath: directoryURL.path) {
                try fileManager.removeItem(at: directoryURL)
            }
            chunks.removeAll(keepingCapacity: false)
            return true
        } catch {
            return false
        }
    }

    static func delete(profileID: String) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let safeProfileID = profileID.replacingOccurrences(of: "/", with: "_")
        let directory = appSupport
            .appendingPathComponent("LocAI/Conversations", isDirectory: true)
            .appendingPathComponent(safeProfileID, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    private func loadIndex() {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else { return }

        let savedChunks = urls.compactMap { url -> (sequence: Int, count: Int, url: URL)? in
            let components = url.deletingPathExtension().lastPathComponent.split(separator: "-")
            guard components.count == 3,
                  components[0] == "chunk",
                  let sequence = Int(components[1]),
                  let count = Int(components[2]),
                  count > 0 else { return nil }
            return (sequence, count, url)
        }.sorted { $0.sequence < $1.sequence }

        var nextIndex = 0
        chunks = savedChunks.map { saved in
            let chunk = Chunk(
                sequence: saved.sequence,
                url: saved.url,
                startIndex: nextIndex,
                messageCount: saved.count
            )
            nextIndex += saved.count
            return chunk
        }
    }
}
