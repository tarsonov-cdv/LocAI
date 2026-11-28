import Foundation

/// A trained LoRA / QLoRA adapter stored on disk:
///
///     <models base>/adapters/<name>/adapter.safetensors   (the weights)
///     <models base>/adapters/<name>/locai_adapter.json    (what we need to re-apply it)
///
/// The weights alone are not enough to use an adapter: the same LoRA layers
/// have to be created on the base model before the weights can be loaded, so
/// the number of layers and the base model name are stored next to them.
nonisolated struct LoRAAdapter: Identifiable, Hashable, Sendable {
    nonisolated struct Metadata: Codable, Hashable, Sendable {
        /// Folder name of the base model (see `LocalModel.path.lastPathComponent`).
        var baseModel: String
        var loraLayers: Int
        var iterations: Int
        /// Bit width of the quantized base model (QLoRA), nil for a full-precision base (plain LoRA).
        var quantizationBits: Int?
        var createdAt: Date
        /// System prompt used during training, applied by default when this adapter is loaded.
        var systemPrompt: String? = nil
    }

    static let weightsFileName = "adapter.safetensors"
    static let metadataFileName = "locai_adapter.json"

    let directory: URL
    var metadata: Metadata

    var id: String { directory.path }
    var displayName: String { directory.lastPathComponent }
    var weightsURL: URL { directory.appendingPathComponent(Self.weightsFileName) }
    var metadataURL: URL { directory.appendingPathComponent(Self.metadataFileName) }

    /// Only an adapter trained on exactly this base model can be applied to it:
    /// tensor shapes differ between models and MLX would fail on a mismatch.
    func isCompatible(with modelDirectory: URL) -> Bool {
        metadata.baseModel == modelDirectory.lastPathComponent
    }

    func writeMetadata() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(metadata).write(to: metadataURL, options: .atomic)
    }

    /// Reads an adapter folder; nil when the weights or the metadata are missing.
    static func load(from directory: URL) -> LoRAAdapter? {
        let fm = FileManager.default
        let weights = directory.appendingPathComponent(weightsFileName)
        let meta = directory.appendingPathComponent(metadataFileName)
        guard fm.fileExists(atPath: weights.path), let data = try? Data(contentsOf: meta) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let metadata = try? decoder.decode(Metadata.self, from: data) else { return nil }
        return LoRAAdapter(directory: directory, metadata: metadata)
    }

    /// Copies weights + metadata into another folder (used for the optional export).
    func copy(to destination: URL) throws {
        let fm = FileManager.default
        if destination.standardizedFileURL.path == directory.standardizedFileURL.path { return }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in [Self.weightsFileName, Self.metadataFileName] {
            let source = directory.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        }
    }
}

/// Reads the quantization of an MLX model folder from its config.json.
///
/// In MLX there is no separate "QLoRA mode": training LoRA adapters on top of
/// a quantized model *is* QLoRA (the 4-bit base weights stay frozen, only the
/// small adapter matrices are trained in higher precision). All we need is to
/// know whether the base is quantized so the UI can say which one it is.
nonisolated enum ModelQuantization {
    static func bits(in modelDirectory: URL) -> Int? {
        let configURL = modelDirectory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["quantization", "quantization_config"] {
            if let section = json[key] as? [String: Any], let bits = section["bits"] as? Int {
                return bits
            }
        }
        return nil
    }
}
