import Foundation
import Observation

/// Ported from the local-storage side of model_manager.py:
/// list_local_gguf_models, list_local_mlx_models, mlx_folder_size_bytes,
/// delete_local_model, get_free_disk_gb, get/set_models_base_dir.
@MainActor
@Observable
final class ModelManager {
    static let shared = ModelManager()

    private(set) var localModels: [LocalModel] = []
    private(set) var localAdapters: [LoRAAdapter] = []

    private let fm = FileManager.default

    private func gguf(under base: URL) -> URL { base.appendingPathComponent("gguf", isDirectory: true) }
    private func mlx(under base: URL) -> URL { base.appendingPathComponent("mlx", isDirectory: true) }
    private func adapters(under base: URL) -> URL { base.appendingPathComponent("adapters", isDirectory: true) }

    func ensureDirectories(base: URL) {
        try? fm.createDirectory(at: gguf(under: base), withIntermediateDirectories: true)
        try? fm.createDirectory(at: mlx(under: base), withIntermediateDirectories: true)
        try? fm.createDirectory(at: adapters(under: base), withIntermediateDirectories: true)
    }

    /// A fresh, unique folder for a new adapter: `<base>/adapters/<model>-<timestamp>`.
    /// Training always writes here (inside the app's own storage, which is
    /// always writable); an optional export copy is made afterwards.
    func newAdapterDirectory(base: URL, modelName: String) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(modelName)-\(formatter.string(from: Date()))"
        return adapters(under: base).appendingPathComponent(name, isDirectory: true)
    }

    /// list_local_gguf_models + list_local_mlx_models combined into one
    /// display list, refreshed after downloads/deletes/base-dir changes.
    func refresh(base: URL) {
        ensureDirectories(base: base)
        var results: [LocalModel] = []

        if let repoDirs = try? fm.contentsOfDirectory(at: gguf(under: base), includingPropertiesForKeys: nil) {
            for repoDir in repoDirs where isDirectory(repoDir) {
                if let files = try? fm.contentsOfDirectory(at: repoDir, includingPropertiesForKeys: [.fileSizeKey]) {
                    let ggufFiles = files.filter { $0.pathExtension.lowercased() == "gguf" }
                    let filesByName = Dictionary(uniqueKeysWithValues: ggufFiles.map { ($0.lastPathComponent, $0) })
                    for file in ggufFiles {
                        let filename = file.lastPathComponent
                        if let shard = GGUFFile.shardInfo(in: filename) {
                            guard shard.index == 1 else { continue }
                            var shardFiles: [URL] = []
                            for index in 1...shard.count {
                                let shardName = "\(shard.stem)-\(String(format: "%05d", index))-of-\(String(format: "%05d", shard.count)).gguf"
                                guard let shardFile = filesByName[shardName] else {
                                    shardFiles.removeAll()
                                    break
                                }
                                shardFiles.append(shardFile)
                            }
                            guard shardFiles.count == shard.count else { continue }
                            let totalSize = shardFiles.reduce(Int64(0)) { $0 + fileSize($1) }
                            results.append(LocalModel(
                                path: file,
                                backend: .llamaCpp,
                                displayName: GGUFFile(repoID: "", filename: filename, sizeBytes: totalSize).displayName,
                                sizeBytes: totalSize
                            ))
                        } else {
                            results.append(LocalModel(path: file, backend: .llamaCpp, displayName: filename, sizeBytes: fileSize(file)))
                        }
                    }
                }
            }
        }

        if let repoDirs = try? fm.contentsOfDirectory(at: mlx(under: base), includingPropertiesForKeys: nil) {
            for repoDir in repoDirs where isDirectory(repoDir) {
                guard fm.fileExists(atPath: repoDir.appendingPathComponent("config.json").path) else { continue }
                results.append(LocalModel(
                    path: repoDir, backend: .mlx,
                    displayName: repoDir.lastPathComponent.replacingOccurrences(of: "__", with: "/"),
                    sizeBytes: folderSizeBytes(repoDir)
                ))
            }
        }

        localModels = results.sorted { $0.displayName < $1.displayName }

        var foundAdapters: [LoRAAdapter] = []
        if let dirs = try? fm.contentsOfDirectory(at: adapters(under: base), includingPropertiesForKeys: nil) {
            for dir in dirs where isDirectory(dir) {
                if let adapter = LoRAAdapter.load(from: dir) { foundAdapters.append(adapter) }
            }
        }
        localAdapters = foundAdapters.sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    func delete(_ adapter: LoRAAdapter) throws {
        guard fm.fileExists(atPath: adapter.directory.path) else { return }
        try fm.removeItem(at: adapter.directory)
    }

    /// delete_local_model: safe for either a single .gguf file or an MLX folder.
    func delete(_ model: LocalModel) throws {
        guard fm.fileExists(atPath: model.path.path) else { return }
        try fm.removeItem(at: model.path)
    }

    /// mlx_folder_size_bytes
    func folderSizeBytes(_ url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += fileSize(file)
        }
        return total
    }

    private func fileSize(_ url: URL) -> Int64 {
        (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        return isDir.boolValue
    }

    /// get_free_disk_gb
    func freeDiskGB(at url: URL) -> Double {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage else { return 0 }
        return Double(capacity) / 1_073_741_824.0
    }

    /// set_models_base_dir(move_existing=true) equivalent.
    func moveModels(from oldBase: URL, to newBase: URL) throws {
        guard oldBase.standardizedFileURL != newBase.standardizedFileURL else { return }
        let subdirectories = ["gguf", "mlx", "adapters"]
        let moves: [(source: URL, destination: URL)] = subdirectories.flatMap { sub in
            let oldDir = oldBase.appendingPathComponent(sub, isDirectory: true)
            let newDir = newBase.appendingPathComponent(sub, isDirectory: true)
            let items = (try? fm.contentsOfDirectory(at: oldDir, includingPropertiesForKeys: nil)) ?? []
            return items.map { ($0, newDir.appendingPathComponent($0.lastPathComponent)) }
        }

        // Check every destination before moving anything, so a name collision
        // cannot delete existing data or leave a partially moved library.
        if let conflict = moves.first(where: { fm.fileExists(atPath: $0.destination.path) }) {
            throw NSError(domain: "ModelManager", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Cannot move models because \(conflict.destination.lastPathComponent) already exists in the destination."
            ])
        }

        ensureDirectories(base: newBase)
        for move in moves {
            try fm.moveItem(at: move.source, to: move.destination)
        }
    }
}
