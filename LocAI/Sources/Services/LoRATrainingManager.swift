import Foundation
import Observation

#if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(MLXOptimizers) && canImport(Tokenizers)
import MLX
import MLXLLM
import MLXLMCommon
import MLXOptimizers
#endif

/// Runs MLX Swift's LoRA training loop against a locally downloaded MLX model.
/// Only adapter weights are trained and saved; the source model is never changed.
///
/// QLoRA needs no separate code path: when the base model is quantized
/// (e.g. mlx-community/...-4bit) MLX converts its layers to quantized LoRA
/// layers, so the frozen base stays 4-bit and only the small adapter trains.
@MainActor
@Observable
final class LoRATrainingManager {
    var isTraining = false
    var status = ""
    var errorMessage: String?
    var completedIterations = 0
    var totalIterations = 0
    var estimatedSecondsRemaining: TimeInterval?
    /// Last line reported by the MLX training loop (iteration, loss, speed / validation loss).
    var lastLogLine = ""
    /// Set after a successful run so the UI can offer "use in chat".
    var lastAdapter: LoRAAdapter?
    private var currentStage = "preparing training"
    @ObservationIgnored private var cancelFlag: CancelFlag?

    /// Asks the training loop to stop at the next progress report. The adapter
    /// trained so far is still saved.
    func stop() {
        cancelFlag?.cancel()
        if isTraining { status = "Stopping…" }
    }

    func train(configuration: LoRATrainingConfiguration) async {
        guard !isTraining else { return }
        isTraining = true
        errorMessage = nil
        lastAdapter = nil
        lastLogLine = ""
        currentStage = "preparing training data"
        status = "Preparing training data…"
        completedIterations = 0
        totalIterations = configuration.iterations
        estimatedSecondsRemaining = nil
        let cancelFlag = CancelFlag()
        self.cancelFlag = cancelFlag
        defer {
            isTraining = false
            self.cancelFlag = nil
        }

        do {
            // These must be the URLs handed out by the file pickers: only those
            // carry a security scope (required on iOS and in the macOS sandbox).
            var scopedURLs = [configuration.datasetURL]
            if let export = configuration.exportDirectory { scopedURLs.append(export) }
            let accessed = scopedURLs.map { url in (url, url.startAccessingSecurityScopedResource()) }
            defer {
                for (url, didAccess) in accessed where didAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            try configuration.validate()

            var examples = try TrainingDatasetLoader.load(url: configuration.datasetURL, systemPrompt: configuration.systemPrompt)
            examples.shuffle()
            let split = try DatasetSplit(examples: examples, batchSize: configuration.batchSize)
            // DatasetSplit owns the train/validation arrays now; release the
            // loader's full source array before the model is loaded.
            examples.removeAll(keepingCapacity: false)
            let quantizationBits = ModelQuantization.bits(in: configuration.modelDirectory)

            #if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(MLXOptimizers) && canImport(Tokenizers)
            currentStage = "creating the adapter folder"
            try FileManager.default.createDirectory(at: configuration.adapterDirectory, withIntermediateDirectories: true)

            // Keep MLX's buffer cache small; the chat model has already been
            // unloaded by the UI so the training run gets the memory.
            GPU.set(cacheLimit: 32 * 1024 * 1024)
            defer { GPU.set(cacheLimit: 0) }

            currentStage = "loading the base model"
            status = "Loading model…"
            let modelConfiguration = ModelConfiguration(directory: configuration.modelDirectory)
            let container = try await LLMModelFactory.shared.loadContainer(configuration: modelConfiguration)

            currentStage = "adding LoRA layers and training"
            status = quantizationBits == nil ? "Training LoRA…" : "Training QLoRA (\(quantizationBits ?? 4)-bit base)…"

            let trainSet = split.train
            let validationSet = split.validation
            let adapterURL = configuration.adapterURL
            let loraLayerCount = configuration.loraLayers
            let batchSize = configuration.batchSize
            let iterations = configuration.iterations
            let learningRate = configuration.learningRate

            let wasStopped = try await container.perform { context -> Bool in
                guard let loraModel = context.model as? LoRAModel else {
                    throw LoRATrainingError.unsupportedModel
                }
                // `loraLinearLayers()` returns the attention layers of *all*
                // transformer blocks; LoRA is applied to the last N of them.
                LoRATrain.convert(model: context.model, layers: Array(loraModel.loraLinearLayers().suffix(loraLayerCount)))

                var parameters = LoRATrain.Parameters()
                parameters.batchSize = batchSize
                parameters.iterations = iterations
                parameters.stepsPerReport = max(1, min(10, iterations))
                parameters.stepsPerEval = max(1, min(100, iterations))
                parameters.validationBatches = max(1, min(10, validationSet.count / batchSize))
                parameters.saveEvery = max(1, min(100, iterations))
                parameters.adapterURL = adapterURL

                let optimizer = Adam(learningRate: learningRate)
                try LoRATrain.train(model: context.model, train: trainSet, validate: validationSet, optimizer: optimizer, tokenizer: context.tokenizer, parameters: parameters) { [weak self] progress in
                    let description = progress.description
                    print("[LoRA] \(description)")
                    var iteration: Int?
                    var speed: Double?
                    if case let .train(it, _, iterationsPerSecond, _) = progress {
                        iteration = it + 1
                        speed = iterationsPerSecond
                    }
                    let completedIteration = iteration
                    let measuredSpeed = speed
                    Task { @MainActor [weak self] in
                        self?.updateProgress(description: description, completed: completedIteration, total: iterations, iterationsPerSecond: measuredSpeed)
                    }
                    return cancelFlag.isCancelled ? .stop : .more
                }
                try LoRATrain.saveLoRAWeights(model: context.model, url: adapterURL)
                return cancelFlag.isCancelled
            }

            currentStage = "saving the adapter"
            let metadata = LoRAAdapter.Metadata(
                baseModel: configuration.modelDirectory.lastPathComponent,
                loraLayers: loraLayerCount,
                iterations: wasStopped ? completedIterations : iterations,
                quantizationBits: quantizationBits,
                createdAt: Date(),
                systemPrompt: configuration.systemPrompt
            )
            let adapter = LoRAAdapter(directory: configuration.adapterDirectory, metadata: metadata)
            try adapter.writeMetadata()
            if let export = configuration.exportDirectory {
                currentStage = "exporting a copy of the adapter"
                try adapter.copy(to: export)
            }

            lastAdapter = adapter
            if !wasStopped { completedIterations = iterations }
            estimatedSecondsRemaining = 0
            status = wasStopped
                ? "Stopped at step \(completedIterations). Adapter saved: \(adapter.displayName)"
                : "Adapter saved: \(adapter.displayName)"
            #else
            throw LoRATrainingError.missingMLX
            #endif
        } catch {
            errorMessage = detailedErrorMessage(for: error)
            status = ""
        }
    }

    private func updateProgress(description: String, completed: Int?, total: Int, iterationsPerSecond: Double?) {
        guard isTraining else { return }
        lastLogLine = description
        guard let completed else { return }
        completedIterations = min(completed, total)
        guard let iterationsPerSecond, iterationsPerSecond > 0 else { return }
        estimatedSecondsRemaining = Double(total - completedIterations) / iterationsPerSecond
    }

    private func detailedErrorMessage(for error: Error) -> String {
        let nsError = error as NSError
        let technicalDetail = nsError.localizedDescription
        if let known = error as? LoRATrainingError {
            return known.errorDescription ?? technicalDetail
        }
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError {
            return "Failed while \(currentStage): permission denied. Pick the dataset / export folder with the Open… button instead of typing the path, and make sure the target has \"User Selected File: Read/Write\" enabled."
        }
        if nsError.domain.lowercased().contains("mlx"), nsError.code == 0 {
            return "MLX failed while \(currentStage), but did not provide a detailed reason. Usually this means the model does not fit into memory: use a 4-bit model (QLoRA), batch size 1 and fewer LoRA layers, and close other heavy apps."
        }
        return "Failed while \(currentStage): \(technicalDetail)"
    }
}

nonisolated private struct JSONValueScanner {
    private enum ScanError: Error {
        case malformedJSON
    }

    private let data: Data

    init(data: Data) {
        self.data = data
    }

    func topLevelRange() throws -> Range<Int> {
        let start = skipWhitespace(from: 0)
        guard start < data.count else { throw ScanError.malformedJSON }
        let end = try valueEnd(from: start)
        guard skipWhitespace(from: end) == data.count else { throw ScanError.malformedJSON }
        return start..<end
    }

    func firstNonWhitespaceByte(in range: Range<Int>) -> UInt8? {
        let index = skipWhitespace(from: range.lowerBound, limit: range.upperBound)
        guard index < range.upperBound else { return nil }
        return data[index]
    }

    func forEachArrayElement(in range: Range<Int>, _ body: (Range<Int>) throws -> Void) throws {
        var index = skipWhitespace(from: range.lowerBound, limit: range.upperBound)
        guard index < range.upperBound, data[index] == 0x5B else { throw ScanError.malformedJSON }
        index += 1

        while true {
            index = skipWhitespace(from: index, limit: range.upperBound)
            guard index < range.upperBound else { throw ScanError.malformedJSON }
            if data[index] == 0x5D { return }

            let elementStart = index
            let elementEnd = try valueEnd(from: elementStart)
            guard elementEnd <= range.upperBound else { throw ScanError.malformedJSON }
            try body(elementStart..<elementEnd)

            index = skipWhitespace(from: elementEnd, limit: range.upperBound)
            guard index < range.upperBound else { throw ScanError.malformedJSON }
            if data[index] == 0x2C {
                index += 1
            } else if data[index] == 0x5D {
                return
            } else {
                throw ScanError.malformedJSON
            }
        }
    }

    func objectProperties(in range: Range<Int>) throws -> [(key: String, valueRange: Range<Int>)] {
        var index = skipWhitespace(from: range.lowerBound, limit: range.upperBound)
        guard index < range.upperBound, data[index] == 0x7B else { throw ScanError.malformedJSON }
        index += 1
        var properties: [(key: String, valueRange: Range<Int>)] = []

        while true {
            index = skipWhitespace(from: index, limit: range.upperBound)
            guard index < range.upperBound else { throw ScanError.malformedJSON }
            if data[index] == 0x7D { return properties }
            guard data[index] == 0x22 else { throw ScanError.malformedJSON }

            let keyEnd = try stringEnd(from: index)
            let keyData = data.subdata(in: index..<keyEnd)
            guard let key = try JSONSerialization.jsonObject(with: keyData, options: [.fragmentsAllowed]) as? String else {
                throw ScanError.malformedJSON
            }

            index = skipWhitespace(from: keyEnd, limit: range.upperBound)
            guard index < range.upperBound, data[index] == 0x3A else { throw ScanError.malformedJSON }
            let valueStart = skipWhitespace(from: index + 1, limit: range.upperBound)
            let valueEnd = try self.valueEnd(from: valueStart)
            guard valueEnd <= range.upperBound else { throw ScanError.malformedJSON }
            properties.append((key, valueStart..<valueEnd))

            index = skipWhitespace(from: valueEnd, limit: range.upperBound)
            guard index < range.upperBound else { throw ScanError.malformedJSON }
            if data[index] == 0x2C {
                index += 1
            } else if data[index] == 0x7D {
                return properties
            } else {
                throw ScanError.malformedJSON
            }
        }
    }

    private func valueEnd(from start: Int) throws -> Int {
        guard start < data.count else { throw ScanError.malformedJSON }
        let first = data[start]

        if first == 0x22 {
            return try stringEnd(from: start)
        }
        if first == 0x5B || first == 0x7B {
            var depth = 0
            var insideString = false
            var escaped = false
            var index = start

            while index < data.count {
                let byte = data[index]
                if insideString {
                    if escaped {
                        escaped = false
                    } else if byte == 0x5C {
                        escaped = true
                    } else if byte == 0x22 {
                        insideString = false
                    }
                } else if byte == 0x22 {
                    insideString = true
                } else if byte == 0x5B || byte == 0x7B {
                    depth += 1
                } else if byte == 0x5D || byte == 0x7D {
                    depth -= 1
                    if depth == 0 { return index + 1 }
                    if depth < 0 { throw ScanError.malformedJSON }
                }
                index += 1
            }
            throw ScanError.malformedJSON
        }

        var index = start
        while index < data.count {
            let byte = data[index]
            if byte == 0x2C || byte == 0x5D || byte == 0x7D || isWhitespace(byte) { break }
            index += 1
        }
        guard index > start else { throw ScanError.malformedJSON }
        return index
    }

    private func stringEnd(from start: Int) throws -> Int {
        guard start < data.count, data[start] == 0x22 else { throw ScanError.malformedJSON }
        var escaped = false
        var index = start + 1
        while index < data.count {
            let byte = data[index]
            if escaped {
                escaped = false
            } else if byte == 0x5C {
                escaped = true
            } else if byte == 0x22 {
                return index + 1
            }
            index += 1
        }
        throw ScanError.malformedJSON
    }

    private func skipWhitespace(from start: Int, limit: Int? = nil) -> Int {
        let end = min(limit ?? data.count, data.count)
        var index = start
        while index < end, isWhitespace(data[index]) {
            index += 1
        }
        return index
    }

    private func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

/// Thread-safe flag shared between the UI and the training loop (which runs
/// on the model container's executor, not on the main actor).
nonisolated final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

nonisolated struct LoRATrainingConfiguration: Sendable {
    /// Must be the picker's URL when the file came from a picker (see `train`).
    let datasetURL: URL
    let modelDirectory: URL
    /// Always inside the app's own storage; weights are written here.
    let adapterDirectory: URL
    /// Optional extra copy of the finished adapter (picker URL).
    let exportDirectory: URL?
    let loraLayers: Int
    let batchSize: Int
    let iterations: Int
    let learningRate: Float
    let systemPrompt: String?

    var adapterURL: URL { adapterDirectory.appendingPathComponent(LoRAAdapter.weightsFileName) }

    init(
        datasetURL: URL,
        modelDirectory: URL,
        adapterDirectory: URL,
        exportDirectory: URL?,
        loraLayers: Int,
        batchSize: Int,
        iterations: Int,
        learningRate: Float,
        systemPrompt: String? = nil
    ) {
        self.datasetURL = datasetURL
        self.modelDirectory = modelDirectory
        self.adapterDirectory = adapterDirectory
        self.exportDirectory = exportDirectory
        self.loraLayers = loraLayers
        self.batchSize = batchSize
        self.iterations = iterations
        self.learningRate = learningRate
        self.systemPrompt = systemPrompt
    }

    func validate() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: datasetURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else { throw LoRATrainingError.invalidDatasetFile }
        // An empty path would silently resolve to the current directory, which
        // exists - so check for it explicitly.
        guard !modelDirectory.lastPathComponent.isEmpty, modelDirectory.path != "/",
              FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path) else {
            throw LoRATrainingError.invalidDirectory("Model")
        }
        guard loraLayers > 0, batchSize > 0, iterations > 0, learningRate > 0 else { throw LoRATrainingError.invalidConfiguration }
    }
}

/// Splits examples into train / validation parts that both hold at least one
/// full batch. MLX's batch iterator cannot work with fewer examples than the
/// batch size.
nonisolated struct DatasetSplit: Sendable {
    let train: [String]
    let validation: [String]

    init(examples: [String], batchSize: Int) throws {
        guard !examples.isEmpty else { throw LoRATrainingError.noExamples }
        let validationCount = max(batchSize, examples.count / 10)
        let needed = batchSize + validationCount
        guard examples.count >= needed else {
            throw LoRATrainingError.tooFewExamples(found: examples.count, needed: needed, batchSize: batchSize)
        }
        validation = Array(examples.suffix(validationCount))
        train = Array(examples.dropLast(validationCount))
    }
}

nonisolated enum LoRATrainingError: LocalizedError {
    case invalidDirectory(String)
    case invalidDatasetFile
    case noExamples
    case tooFewExamples(found: Int, needed: Int, batchSize: Int)
    case invalidConfiguration
    case unsupportedModel
    case missingMLX

    var errorDescription: String? {
        switch self {
        case .invalidDirectory(let name): "\(name) folder was not found or is not an MLX model (no config.json)."
        case .invalidDatasetFile: "Choose a JSON, JSONL, or TXT dataset file."
        case .noExamples: "No training examples were found in the dataset file. Check its format."
        case .tooFewExamples(let found, let needed, let batchSize): "The dataset has \(found) examples, but batch size \(batchSize) needs at least \(needed) (training and validation parts must each fill one batch). Add examples or lower the batch size."
        case .invalidConfiguration: "LoRA layers, batch size, iterations, and learning rate must be greater than zero."
        case .unsupportedModel: "This MLX model architecture does not support LoRA training."
        case .missingMLX: "MLX training libraries are not linked to this target (\(Self.linkDiagnostics))."
        }
    }

    /// Which of the modules the training code needs cannot be imported.
    private static var linkDiagnostics: String {
        var missing: [String] = []
        #if !canImport(MLX)
        missing.append("MLX")
        #endif
        #if !canImport(MLXLLM)
        missing.append("MLXLLM")
        #endif
        #if !canImport(MLXLMCommon)
        missing.append("MLXLMCommon")
        #endif
        #if !canImport(MLXOptimizers)
        missing.append("MLXOptimizers")
        #endif
        #if !canImport(Tokenizers)
        missing.append("Tokenizers")
        #endif
        return missing.isEmpty ? "all modules found" : "missing: " + missing.joined(separator: ", ")
    }
}

nonisolated enum TrainingDatasetLoader {
    /// ChatML (Qwen). Every turn ends with <|im_end|> so the model learns where
    /// to stop. If you switch to a non-Qwen base model, change this format.
    private static func turn(_ role: String, _ content: String) -> String {
        "<|im_start|>\(role)\n\(content)<|im_end|>"
    }

    private static func chat(_ user: String, _ assistant: String, systemPrompt: String?) -> String {
        var turns: [String] = []
        if let systemPrompt, !systemPrompt.isEmpty { turns.append(turn("system", systemPrompt)) }
        turns.append(turn("user", user))
        turns.append(turn("assistant", assistant))
        return turns.joined(separator: "\n")
    }

    static func load(url: URL, systemPrompt: String?) throws -> [String] {
        switch url.pathExtension.lowercased() {
        case "json":
            return try jsonExamples(from: url, systemPrompt: systemPrompt)
        case "jsonl":
            var parsedExamples: [String] = []
            try forEachLine(in: url) { lineData in
                guard let object = try? JSONSerialization.jsonObject(with: lineData) else { return }
                parsedExamples.append(contentsOf: examples(from: object, systemPrompt: systemPrompt))
            }
            return parsedExamples
        case "txt":
            // Read incrementally so large datasets don't also occupy a second
            // full-file String while examples are being assembled.
            var parsedExamples: [String] = []
            try forEachLine(in: url) { lineData in
                guard let line = String(data: lineData, encoding: .utf8), !line.isEmpty else { return }
                parsedExamples.append(line)
            }
            return parsedExamples
        default:
            throw LoRATrainingError.invalidDatasetFile
        }
    }

    /// Delivers UTF-8 lines from a bounded read buffer instead of materializing
    /// the entire JSONL/TXT file as a String.
    private static func forEachLine(in url: URL, _ body: (Data) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var pending = Data()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            var start = chunk.startIndex
            while let newline = chunk[start...].firstIndex(of: 0x0A) {
                pending.append(chunk[start..<newline])
                if pending.last == 0x0D { pending.removeLast() }
                try body(pending)
                pending.removeAll(keepingCapacity: true)
                start = chunk.index(after: newline)
            }
            pending.append(chunk[start...])
        }
        if !pending.isEmpty {
            if pending.last == 0x0D { pending.removeLast() }
            try body(pending)
        }
    }

    /// Maps the JSON file and decodes one top-level array element at a time.
    /// This avoids holding both a full-file Data buffer and a full JSON object
    /// tree while building the training examples.
    private static func jsonExamples(from url: URL, systemPrompt: String?) throws -> [String] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let scanner = JSONValueScanner(data: data)
        let rootRange = try scanner.topLevelRange()

        switch scanner.firstNonWhitespaceByte(in: rootRange) {
        case 0x5B: // [
            var parsedExamples: [String] = []
            try scanner.forEachArrayElement(in: rootRange) { elementRange in
                let elementData = data.subdata(in: elementRange)
                let object = try JSONSerialization.jsonObject(with: elementData, options: [.fragmentsAllowed])
                parsedExamples.append(contentsOf: examples(from: object, systemPrompt: systemPrompt))
            }
            return parsedExamples

        case 0x7B: // {
            let properties = try scanner.objectProperties(in: rootRange)
            let dataProperty = properties.first { $0.key == "data" }
            let examplesProperty = properties.first { $0.key == "examples" }
            if let property = dataProperty ?? examplesProperty {
                var parsedExamples: [String] = []
                if scanner.firstNonWhitespaceByte(in: property.valueRange) == 0x5B {
                    try scanner.forEachArrayElement(in: property.valueRange) { elementRange in
                        let elementData = data.subdata(in: elementRange)
                        let object = try JSONSerialization.jsonObject(with: elementData, options: [.fragmentsAllowed])
                        parsedExamples.append(contentsOf: examples(from: object, systemPrompt: systemPrompt))
                    }
                } else {
                    let valueData = data.subdata(in: property.valueRange)
                    let object = try JSONSerialization.jsonObject(with: valueData, options: [.fragmentsAllowed])
                    parsedExamples.append(contentsOf: examples(from: object, systemPrompt: systemPrompt))
                }
                return parsedExamples
            }

            // A standalone example object is usually small; preserve support for
            // direct prompt/completion, Alpaca, and chat-message JSON records.
            let object = try JSONSerialization.jsonObject(with: data.subdata(in: rootRange))
            return examples(from: object, systemPrompt: systemPrompt)

        default:
            let object = try JSONSerialization.jsonObject(
                with: data.subdata(in: rootRange),
                options: [.fragmentsAllowed]
            )
            return examples(from: object, systemPrompt: systemPrompt)
        }
    }

    private static func examples(from object: Any, systemPrompt: String?) -> [String] {
        if let strings = object as? [String] { return strings.filter { !$0.isEmpty } }
        if let dictionary = object as? [String: Any] {
            if let items = dictionary["data"] ?? dictionary["examples"] { return examples(from: items, systemPrompt: systemPrompt) }
            if let text = dictionary["text"] as? String { return text.isEmpty ? [] : [text] }
            if let prompt = dictionary["prompt"] as? String, let completion = dictionary["completion"] as? String { return [chat(prompt, completion, systemPrompt: systemPrompt)] }
            // Alpaca style: instruction (+ optional input) -> output
            if let instruction = dictionary["instruction"] as? String, let output = dictionary["output"] as? String {
                let input = (dictionary["input"] as? String) ?? ""
                return [chat([instruction, input].filter { !$0.isEmpty }.joined(separator: "\n"), output, systemPrompt: systemPrompt)]
            }
            if let question = dictionary["question"] as? String, let answer = dictionary["answer"] as? String { return [chat(question, answer, systemPrompt: systemPrompt)] }
            if let input = dictionary["input"] as? String, let output = dictionary["output"] as? String { return [chat(input, output, systemPrompt: systemPrompt)] }
            if let messages = dictionary["messages"] as? [[String: Any]] {
                var turns = messages.compactMap { message -> String? in
                    guard
                        let role = message["role"] as? String,
                        let content = message["content"] as? String,
                        !content.isEmpty,
                        ["system", "user", "assistant"].contains(role)
                    else {
                        return nil
                    }
                    return turn(role, content)
                }
                let hasSystem = messages.contains { ($0["role"] as? String) == "system" }
                if !hasSystem, let systemPrompt, !systemPrompt.isEmpty { turns.insert(turn("system", systemPrompt), at: 0) }
                return turns.isEmpty ? [] : [turns.joined(separator: "\n")]
            }
        }
        if let items = object as? [Any] { return items.flatMap { examples(from: $0, systemPrompt: systemPrompt) } }
        return []
    }
}
