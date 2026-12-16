import Foundation
import LlamaSwift

/// llama.cpp C API backend. All native handles are accessed on one serial
/// queue so generation, cancellation, model replacement, and teardown cannot
/// race one another.
final class LlamaCppChatBackend: ChatBackend, @unchecked Sendable {
    private let queue = DispatchQueue(label: "LocAI.LlamaCppBackend")
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var activeGeneration: GenerationControl?
    var supportsThinking: Bool { false }

    private static let backendLock = NSLock()
    private static var didInitializeBackend = false

    func load(
        path: URL,
        budgetGB: Double,
        forceSwap: Bool,
        contextLengthOverride: Int?,
        adapter: LoRAAdapter?
    ) async throws -> RuntimeConfig {
        guard path.pathExtension.lowercased() == "gguf" else {
            throw LlamaCppError.unsupportedFile
        }

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    self.freeModel()
                    Self.initializeBackendIfNeeded()

                    let runtime = RuntimeConfigCalculator.suggest(
                        budgetGB: budgetGB,
                        forceSwap: forceSwap,
                        contextLengthOverride: contextLengthOverride
                    )
                    let contextSize = max(512, runtime.contextLength)
                    let batchSize = max(1, min(runtime.batchSize, contextSize))
                    let modelParams = llama_model_default_params()
                    var configuredModelParams = modelParams
                    configuredModelParams.n_gpu_layers = Int32(clamping: runtime.gpuLayers)

                    guard FileManager.default.fileExists(atPath: path.path) else {
                        throw LlamaCppError.modelFileMissing
                    }

                    let loadedModel = path.path.withCString {
                        llama_model_load_from_file($0, configuredModelParams)
                    }
                    guard let loadedModel else {
                        throw LlamaCppError.modelLoadFailed
                    }

                    var contextParams = llama_context_default_params()
                    contextParams.n_ctx = UInt32(contextSize)
                    contextParams.n_batch = UInt32(batchSize)
                    let threadCount = Int32(max(1, min(8, ProcessInfo.processInfo.processorCount - 2)))
                    contextParams.n_threads = threadCount
                    contextParams.n_threads_batch = threadCount

                    guard let loadedContext = llama_init_from_model(loadedModel, contextParams) else {
                        llama_model_free(loadedModel)
                        throw LlamaCppError.contextLoadFailed
                    }
                    guard let loadedVocab = llama_model_get_vocab(loadedModel) else {
                        llama_free(loadedContext)
                        llama_model_free(loadedModel)
                        throw LlamaCppError.vocabularyUnavailable
                    }

                    self.model = loadedModel
                    self.context = loadedContext
                    self.vocab = loadedVocab
                    continuation.resume(returning: RuntimeConfig(
                        contextLength: Int(llama_n_ctx(loadedContext)),
                        gpuLayers: runtime.gpuLayers,
                        batchSize: batchSize,
                        forceSwap: runtime.forceSwap
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func streamChat(
        messages: [ChatMessage],
        maxTokens: Int,
        temperature: Float,
        topP: Float,
        topK: Int,
        repetitionPenalty: Float,
        thinkingEnabled: Bool
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let control = GenerationControl()
            queue.async {
                self.activeGeneration = control
                do {
                    guard let model = self.model, let context = self.context, let vocab = self.vocab else {
                        throw LlamaCppError.modelNotLoaded
                    }

                    let prompt = try Self.formattedPrompt(messages, model: model)
                    let tokens = try Self.tokenize(prompt, vocab: vocab)
                    let contextLimit = Int(llama_n_ctx(context))
                    guard tokens.count < contextLimit else {
                        throw LlamaCppError.promptExceedsContext
                    }
                    let tokenLimit = min(max(1, maxTokens), contextLimit - tokens.count)
                    guard tokenLimit > 0 else {
                        throw LlamaCppError.promptExceedsContext
                    }

                    guard let batch = llama_batch_ext_init(context) else {
                        throw LlamaCppError.batchCreationFailed
                    }
                    defer { llama_batch_ext_free(batch) }

                    // Each request evaluates the full conversation from position zero.
                    // Clear the previous turn's KV cache before evaluating that prompt.
                    llama_memory_clear(llama_get_memory(context), false)
                    try Self.evaluatePrompt(tokens, batch: batch, context: context)

                    guard let sampler = Self.makeSampler(
                        vocab: vocab,
                        temperature: temperature,
                        topP: topP,
                        topK: topK,
                        repetitionPenalty: repetitionPenalty
                    ) else {
                        throw LlamaCppError.samplerCreationFailed
                    }
                    defer { llama_sampler_free(sampler) }

                    var position = Int32(tokens.count)
                    var pendingUTF8: [UInt8] = []

                    for _ in 0..<tokenLimit {
                        guard !control.isCancelled else { break }
                        let token = llama_sampler_sample(sampler, context, -1)
                        if llama_vocab_is_eog(vocab, token) {
                            break
                        }

                        pendingUTF8.append(contentsOf: try Self.tokenPiece(token, vocab: vocab))
                        if let text = String(bytes: pendingUTF8, encoding: .utf8) {
                            if !text.isEmpty { continuation.yield(text) }
                            pendingUTF8.removeAll(keepingCapacity: true)
                        }

                        llama_batch_ext_clear(batch)
                        let index = llama_batch_ext_add_token(batch, 0, token)
                        guard index >= 0 else { throw LlamaCppError.batchAddFailed }
                        var tokenPosition = position
                        llama_batch_ext_set_pos(batch, index, &tokenPosition)
                        llama_batch_ext_set_output_logits(batch, index, true)
                        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                            throw LlamaCppError.generationFailed
                        }
                        position += 1
                    }

                    if !pendingUTF8.isEmpty {
                        continuation.yield(String(decoding: pendingUTF8, as: UTF8.self))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                self.activeGeneration = nil
            }

            continuation.onTermination = { @Sendable _ in
                control.cancel()
            }
        }
    }

    func unload() {
        queue.sync {
            activeGeneration?.cancel()
            freeModel()
        }
    }

    private func freeModel() {
        if let context {
            llama_free(context)
        }
        if let model {
            llama_model_free(model)
        }
        context = nil
        model = nil
        vocab = nil
        activeGeneration = nil
    }

    private static func initializeBackendIfNeeded() {
        backendLock.lock()
        defer { backendLock.unlock() }
        guard !didInitializeBackend else { return }
        llama_backend_init()
        didInitializeBackend = true
    }

    private static func formattedPrompt(_ messages: [ChatMessage], model: OpaquePointer) throws -> String {
        guard !messages.isEmpty else { throw LlamaCppError.emptyConversation }

        let rolePointers = messages.map { strdup($0.role.rawValue) }
        let contentPointers = messages.map { strdup($0.content) }
        defer {
            rolePointers.forEach { if let pointer = $0 { free(pointer) } }
            contentPointers.forEach { if let pointer = $0 { free(pointer) } }
        }
        guard rolePointers.allSatisfy({ $0 != nil }), contentPointers.allSatisfy({ $0 != nil }) else {
            throw LlamaCppError.promptFormattingFailed
        }

        let chat = zip(rolePointers, contentPointers).map { role, content in
            llama_chat_message(role: UnsafePointer(role!), content: UnsafePointer(content!))
        }
        let template = llama_model_chat_template(model, nil)
        let initialCapacity = max(1_024, messages.reduce(0) { $0 + $1.content.utf8.count * 2 } + 1_024)
        var output = [CChar](repeating: 0, count: initialCapacity)

        let result = chat.withUnsafeBufferPointer { chatBuffer in
            output.withUnsafeMutableBufferPointer { outputBuffer in
                llama_chat_apply_template(
                    template,
                    chatBuffer.baseAddress,
                    chatBuffer.count,
                    true,
                    outputBuffer.baseAddress,
                    Int32(outputBuffer.count)
                )
            }
        }
        guard result >= 0 else { throw LlamaCppError.chatTemplateUnsupported }
        if Int(result) >= output.count {
            output = [CChar](repeating: 0, count: Int(result) + 1)
            let retryResult = chat.withUnsafeBufferPointer { chatBuffer in
                output.withUnsafeMutableBufferPointer { outputBuffer in
                    llama_chat_apply_template(
                        template,
                        chatBuffer.baseAddress,
                        chatBuffer.count,
                        true,
                        outputBuffer.baseAddress,
                        Int32(outputBuffer.count)
                    )
                }
            }
            guard retryResult >= 0, Int(retryResult) < output.count else {
                throw LlamaCppError.promptFormattingFailed
            }
        }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func tokenize(_ prompt: String, vocab: OpaquePointer) throws -> [llama_token] {
        let byteCount = prompt.utf8.count
        guard byteCount < Int(Int32.max) else { throw LlamaCppError.promptFormattingFailed }
        var tokens = [llama_token](repeating: 0, count: max(8, byteCount + 8))

        var tokenCount = prompt.withCString { promptCString in
            tokens.withUnsafeMutableBufferPointer { buffer in
                llama_tokenize(
                    vocab,
                    promptCString,
                    Int32(byteCount),
                    buffer.baseAddress,
                    Int32(buffer.count),
                    true,
                    true
                )
            }
        }

        if tokenCount < 0 {
            let needed = Int(-tokenCount)
            tokens = [llama_token](repeating: 0, count: needed)
            tokenCount = prompt.withCString { promptCString in
                tokens.withUnsafeMutableBufferPointer { buffer in
                    llama_tokenize(
                        vocab,
                        promptCString,
                        Int32(byteCount),
                        buffer.baseAddress,
                        Int32(buffer.count),
                        true,
                        true
                    )
                }
            }
        }
        guard tokenCount > 0 else { throw LlamaCppError.tokenizationFailed }
        return Array(tokens.prefix(Int(tokenCount)))
    }

    private static func evaluatePrompt(
        _ tokens: [llama_token],
        batch: OpaquePointer,
        context: OpaquePointer
    ) throws {
        for start in stride(from: 0, to: tokens.count, by: max(1, Int(llama_n_batch(context)))) {
            let end = min(tokens.count, start + Int(llama_n_batch(context)))
            llama_batch_ext_clear(batch)
            for index in start..<end {
                let batchIndex = llama_batch_ext_add_token(batch, 0, tokens[index])
                guard batchIndex >= 0 else { throw LlamaCppError.batchAddFailed }
                var position = Int32(index)
                llama_batch_ext_set_pos(batch, batchIndex, &position)
                llama_batch_ext_set_output_logits(batch, batchIndex, index == tokens.count - 1)
            }
            guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                throw LlamaCppError.promptEvaluationFailed
            }
        }
    }

    private static func makeSampler(
        vocab: OpaquePointer,
        temperature: Float,
        topP: Float,
        topK: Int,
        repetitionPenalty: Float
    ) -> UnsafeMutablePointer<llama_sampler>? {
        let params = llama_sampler_chain_default_params()
        guard let chain = llama_sampler_chain_init(params) else { return nil }

        if repetitionPenalty > 1 {
            llama_sampler_chain_add(
                chain,
                llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, repetitionPenalty, 0, 0)
            )
        }
        if temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            if topK > 0 {
                llama_sampler_chain_add(chain, llama_sampler_init_top_k(Int32(clamping: topK)))
            }
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(max(0.01, min(1, topP)), 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature))
            llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))
        }
        return chain
    }

    private static func tokenPiece(_ token: llama_token, vocab: OpaquePointer) throws -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 8)
        var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if length < 0 {
            guard length != Int32.min else { throw LlamaCppError.tokenDecodingFailed }
            buffer = [CChar](repeating: 0, count: Int(-length))
            length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        guard length >= 0 else { throw LlamaCppError.tokenDecodingFailed }
        return buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
    }
}

private final class GenerationControl: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var cancelled = false

    nonisolated var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    nonisolated func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

private enum LlamaCppError: LocalizedError {
    case unsupportedFile
    case modelFileMissing
    case modelLoadFailed
    case contextLoadFailed
    case vocabularyUnavailable
    case modelNotLoaded
    case promptExceedsContext
    case batchCreationFailed
    case samplerCreationFailed
    case batchAddFailed
    case promptEvaluationFailed
    case generationFailed
    case emptyConversation
    case promptFormattingFailed
    case chatTemplateUnsupported
    case tokenizationFailed
    case tokenDecodingFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFile: "Choose a .gguf model file."
        case .modelFileMissing: "The GGUF model file could not be found."
        case .modelLoadFailed: "llama.cpp could not load this GGUF model."
        case .contextLoadFailed: "llama.cpp could not allocate the model context. Try a smaller context or enable force swap."
        case .vocabularyUnavailable: "The model vocabulary could not be read."
        case .modelNotLoaded: "No GGUF model is loaded."
        case .promptExceedsContext: "The conversation is too long for this model context."
        case .batchCreationFailed: "llama.cpp could not allocate a generation batch."
        case .samplerCreationFailed: "llama.cpp could not create the sampler."
        case .batchAddFailed: "llama.cpp could not add a token to the batch."
        case .promptEvaluationFailed: "llama.cpp failed while evaluating the prompt."
        case .generationFailed: "llama.cpp failed during token generation."
        case .emptyConversation: "The conversation has no messages."
        case .promptFormattingFailed: "The conversation could not be formatted for this model."
        case .chatTemplateUnsupported: "This GGUF model uses a chat template that llama.cpp cannot apply."
        case .tokenizationFailed: "The prompt could not be tokenized."
        case .tokenDecodingFailed: "A generated token could not be decoded."
        }
    }
}
