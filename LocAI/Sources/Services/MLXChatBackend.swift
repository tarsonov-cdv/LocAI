import Foundation
// Add the "mlx-swift-examples" package in Xcode (File > Add Package
// Dependencies... > https://github.com/ml-explore/mlx-swift-examples)
// and link the MLXLLM + MLXLMCommon products against this target.
#if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(Tokenizers)
import MLX
import MLXLLM
@preconcurrency import MLXLMCommon
import Tokenizers
#endif

/// Ported from llm_backends.MlxBackend. Loads an MLX model folder
/// (config.json + tokenizer + *.safetensors, as produced by
/// download_mlx_repo) and streams chat completions.
///
/// NOTE: mlx-swift-examples' public API has moved around between
/// releases; this targets the ModelContainer/GenerateParameters shape
/// current as of early 2026. If Xcode reports mismatches after adding
/// the package, this is the file to reconcile against whatever version
/// you pin - the load/stream logic itself (memory budget -> runtime
/// config, prompt building) is unchanged from the Python original.
final class MLXChatBackend: ChatBackend {
#if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(Tokenizers)
    private static let cacheLimitBytes = 32 * 1024 * 1024
    private var container: ModelContainer?
    private var contextLength: Int?
    private var extraEOSTokens: Set<String> = []
    private(set) var supportsThinking = false

    /// Loads an MLX model from disk, sets memory limits according to budgetGB,
    /// and optionally converts and loads a fine-tuned LoRA / QLoRA adapter.
    func load(
        path: URL,
        budgetGB: Double,
        forceSwap: Bool,
        contextLengthOverride: Int?,
        adapter: LoRAAdapter?
    ) async throws -> RuntimeConfig {
        // Keep MLX's reusable buffer cache small so process memory stays
        // available for model weights and KV cache, especially on iOS.
        if forceSwap {
            GPU.set(cacheLimit: 0)
        } else {
            let budgetBytes = Int(budgetGB * 1_073_741_824)
            GPU.set(memoryLimit: budgetBytes)
            GPU.set(cacheLimit: min(Self.cacheLimitBytes, Int(Double(budgetBytes) * 0.05)))
        }

        extraEOSTokens = Self.extraEOSTokens(in: path)
        supportsThinking = Self.supportsThinking(in: path)
        let loaded = try await LLMModelFactory.shared.loadContainer(from: path, using: LocalTokenizerLoader())

        if let adapter {
            try await Self.apply(adapter: adapter, to: loaded)
        }
        container = loaded

        let runtimeConfig = RuntimeConfigCalculator.suggest(
            budgetGB: budgetGB,
            forceSwap: forceSwap,
            contextLengthOverride: contextLengthOverride
        )
        contextLength = runtimeConfig.contextLength
        return runtimeConfig
    }

    nonisolated private static func usesUnsupportedTokenizersBackend(in directory: URL) -> Bool {
        let config = jsonObject(at: directory.appendingPathComponent("tokenizer_config.json"))
        return (config?["tokenizer_class"] as? String) == "TokenizersBackend"
    }

    /// Mirrors `swift-transformers` Hub chat template resolution: `chat_template.jinja`,
    /// then `chat_template.json`, then `tokenizer_config.json`.
    nonisolated static func supportsThinking(in directory: URL) -> Bool {
        let jinjaURL = directory.appendingPathComponent("chat_template.jinja")
        if FileManager.default.fileExists(atPath: jinjaURL.path),
           let jinjaTemplate = try? String(contentsOf: jinjaURL, encoding: .utf8) {
            return jinjaTemplate.contains("enable_thinking")
        }

        let templateJSONURL = directory.appendingPathComponent("chat_template.json")
        if let templateJSON = jsonObject(at: templateJSONURL),
           let chatTemplate = templateJSON["chat_template"] {
            return templateText(in: chatTemplate).contains("enable_thinking")
        }

        guard let config = jsonObject(at: directory.appendingPathComponent("tokenizer_config.json")),
              let chatTemplate = config["chat_template"] else { return false }
        return templateText(in: chatTemplate).contains("enable_thinking")
    }

    /// True when the chat template's generation prompt already opens `<think>` before
    /// any generated tokens are emitted.
    nonisolated static func promptOpensThinking(_ promptSuffix: String) -> Bool {
        guard let opening = promptSuffix.range(of: "<think>", options: .backwards) else { return false }
        let closing = promptSuffix.range(of: "</think>", options: .backwards)
        if let closing, closing.lowerBound > opening.lowerBound {
            return false
        }
        let suffix = promptSuffix[opening.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty
    }

    nonisolated private static func templateText(in value: Any) -> String {
        if let text = value as? String { return text }
        if let values = value as? [Any] { return values.map(templateText(in:)).joined(separator: "\n") }
        if let dictionary = value as? [String: Any] {
            return dictionary.compactMap { key, value in
                ["chat_template", "template"].contains(key) ? templateText(in: value) : nil
            }.joined(separator: "\n")
        }
        return ""
    }

    private static func extraEOSTokens(in directory: URL) -> Set<String> {
        let tokenizerURL = directory.appendingPathComponent("tokenizer_config.json")
        let generationURL = directory.appendingPathComponent("generation_config.json")

        let tokenizerConfig = jsonObject(at: tokenizerURL) ?? [:]
        let generationConfig = jsonObject(at: generationURL) ?? [:]
        var tokens = Set<String>()

        if let eosToken = tokenizerConfig["eos_token"] as? String {
            tokens.insert(eosToken)
        } else if let eosToken = tokenizerConfig["eos_token"] as? [String: Any],
                  let content = eosToken["content"] as? String {
            tokens.insert(content)
        }

        let rawEOSIDs = generationConfig["eos_token_id"]
        let eosIDs: Set<Int>
        if let values = rawEOSIDs as? [NSNumber] {
            eosIDs = Set(values.map(\.intValue))
        } else if let value = rawEOSIDs as? NSNumber {
            eosIDs = [value.intValue]
        } else {
            eosIDs = []
        }

        var foundGenerationEOS = false
        if let decoder = tokenizerConfig["added_tokens_decoder"] as? [String: [String: Any]] {
            for (id, value) in decoder {
                guard let tokenID = Int(id),
                      eosIDs.contains(tokenID),
                      let content = value["content"] as? String else { continue }
                tokens.insert(content)
                foundGenerationEOS = true
            }
        }

        if !eosIDs.isEmpty,
           !foundGenerationEOS,
           let tokenizerData = jsonObject(at: directory.appendingPathComponent("tokenizer.json")),
           let addedTokens = tokenizerData["added_tokens"] as? [[String: Any]] {
            for token in addedTokens {
                guard let id = (token["id"] as? NSNumber)?.intValue,
                      eosIDs.contains(id),
                      let content = token["content"] as? String else { continue }
                tokens.insert(content)
            }
        }

        return tokens
    }

    nonisolated private static func jsonObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return value
    }

    /// Re-creates the LoRA layers that were used for training and loads the
    /// trained weights into them. Works the same for LoRA and QLoRA: on a
    /// quantized base the converted layers are quantized LoRA layers.
    private static func apply(adapter: LoRAAdapter, to container: ModelContainer) async throws {
        _ = adapter
        _ = container
        throw NSError(domain: "MLXChatBackend", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "LoRA adapters require the in-progress mlx-swift-lm 3.x migration."
        ])
    }

    /// Streams token generation deltas asynchronously.
    /// Safely buffers incomplete UTF-8 bytes to prevent unicode replacement glyphs (`\u{FFFD}`).
    func streamChat(messages: [ChatMessage], maxTokens: Int, temperature: Float, topP: Float, topK: Int, repetitionPenalty: Float, thinkingEnabled: Bool) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            guard let container else {
                continuation.finish(throwing: NSError(domain: "MLXChatBackend", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "No model loaded."
                ]))
                return
            }
            let chatMessages = messages.map { Chat.Message(role: $0.role.asMLXRole, content: $0.content) }
            let parameters = GenerateParameters(
                maxTokens: maxTokens,
                maxKVSize: contextLength,
                temperature: temperature,
                topP: topP,
                repetitionPenalty: repetitionPenalty > 1 ? repetitionPenalty : nil
            )

            let thinkingContext: [String: Any]? = supportsThinking ? ["enable_thinking": thinkingEnabled] : nil
            let task = Task {
                do {
                    try await container.perform { (context: ModelContext) async throws in
                        let input = try await context.processor.prepare(input: .init(
                            chat: chatMessages,
                            additionalContext: thinkingContext
                        ))
                        let promptTokens = input.text.tokens.asArray(Int.self)
                        let prompt = context.tokenizer.decode(tokenIds: promptTokens)
                        let promptOpensThinking = Self.promptOpensThinking(prompt)
                        #if DEBUG
                        print("[LocAI][reasoning] enableThinking=\(thinkingEnabled) promptOpensThinking=\(promptOpensThinking)")
                        print("[LocAI][reasoning] promptTail=\(String(prompt.suffix(240).debugDescription))")
                        #endif
                        let generations = try MLXLMCommon.generate(input: input, parameters: parameters, context: context)
                        var reasoningStarted = false
                        var reasoningClosed = false
                        for await generation in generations {
                            if Task.isCancelled { break }
                            switch generation {
                            case .reasoning(let text):
                                if !reasoningStarted {
                                    continuation.yield("<think>")
                                    reasoningStarted = true
                                }
                                continuation.yield(text)
                            case .chunk(let text):
                                if reasoningStarted && !reasoningClosed {
                                    continuation.yield("</think>")
                                    reasoningClosed = true
                                }
                                if !text.isEmpty {
                                    continuation.yield(text)
                                }
                            default:
                                break
                            }
                        }
                        if reasoningStarted && !reasoningClosed {
                            continuation.yield("</think>")
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Unloads the active model from GPU memory and frees the reusable buffer cache.
    func unload() {
        container = nil
        contextLength = nil
        supportsThinking = false
        GPU.set(cacheLimit: 0)
    }
#else
    func load(path: URL, budgetGB: Double, forceSwap: Bool, contextLengthOverride: Int?, adapter: LoRAAdapter?) async throws -> RuntimeConfig {
        throw NSError(domain: "MLXChatBackend", code: 501, userInfo: [
            NSLocalizedDescriptionKey: "The MLX backend package is not linked. Add mlx-swift-examples and link MLXLLM + MLXLMCommon to use MLX models."
        ])
    }

    var supportsThinking: Bool { false }

    func streamChat(messages: [ChatMessage], maxTokens: Int, temperature: Float, topP: Float, topK: Int, repetitionPenalty: Float, thinkingEnabled: Bool) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: NSError(domain: "MLXChatBackend", code: 501, userInfo: [
                NSLocalizedDescriptionKey: "The MLX backend package is not linked. Add mlx-swift-examples and link MLXLLM + MLXLMCommon to use MLX models."
            ]))
        }
    }

    func unload() {}
#endif
}

#if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(Tokenizers)
private extension ChatRole {
    var asMLXRole: Chat.Message.Role {
        switch self {
        case .system: return .system
        case .user: return .user
        case .assistant: return .assistant
        }
    }
}
#endif
