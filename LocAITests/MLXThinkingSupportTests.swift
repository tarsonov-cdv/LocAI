import Foundation
import Testing
@testable import LocAI

@MainActor
struct MLXThinkingSupportTests {
    #if canImport(MLX) && canImport(MLXLLM) && canImport(MLXLMCommon) && canImport(Tokenizers)
    @Test func detectsEnableThinkingInJinjaFile() throws {
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try "{}"
            .write(to: dir.appendingPathComponent("tokenizer_config.json"), atomically: true, encoding: .utf8)
        try "{% if enable_thinking is defined and enable_thinking is false %}<think>\n\n</think>\n\n{% endif %}"
            .write(to: dir.appendingPathComponent("chat_template.jinja"), atomically: true, encoding: .utf8)

        #expect(MLXChatBackend.supportsThinking(in: dir))
    }

    @Test func jinjaTemplateOverridesTokenizerConfig() throws {
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try #"{"chat_template":"{% if enable_thinking %}{% endif %}"}"#
            .write(to: dir.appendingPathComponent("tokenizer_config.json"), atomically: true, encoding: .utf8)
        try "{{ messages }}"
            .write(to: dir.appendingPathComponent("chat_template.jinja"), atomically: true, encoding: .utf8)

        #expect(!MLXChatBackend.supportsThinking(in: dir))
    }

    @Test func detectsEnableThinkingInChatTemplateJSON() throws {
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try #"{"chat_template":"{% if enable_thinking %}{% endif %}"}"#
            .write(to: dir.appendingPathComponent("chat_template.json"), atomically: true, encoding: .utf8)

        #expect(MLXChatBackend.supportsThinking(in: dir))
    }

    @Test func detectsEnableThinkingInTokenizerConfig() throws {
        let dir = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try #"{"chat_template":[{"name":"default","template":"{% if enable_thinking %}{% endif %}"}]}"#
            .write(to: dir.appendingPathComponent("tokenizer_config.json"), atomically: true, encoding: .utf8)

        #expect(MLXChatBackend.supportsThinking(in: dir))
    }

    @Test func detectsPromptOpenedThinkBlock() {
        #expect(MLXChatBackend.promptOpensThinking("<|im_start|>assistant\n<think>\n"))
        #expect(MLXChatBackend.promptOpensThinking("<|im_start|>assistant\n  <think>   "))
        #expect(MLXChatBackend.promptOpensThinking("<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\n<think>\n"))
        #expect(!MLXChatBackend.promptOpensThinking("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
        #expect(!MLXChatBackend.promptOpensThinking("<|im_start|>assistant\n"))
    }
    #endif

    @Test func parserHandlesPromptOpenedThinkPrefix() {
        var parser = AssistantOutputParser()
        var response = ""
        var thinking = ""
        for piece in ["<think>", "step 1", "\n</think>\n\n", "Final answer"] {
            let chunk = parser.append(piece)
            response += chunk.response
            thinking += chunk.thinking
        }
        let remainder = parser.finish()
        response += remainder.response
        thinking += remainder.thinking

        #expect(thinking == "step 1\n")
        #expect(response == "\n\nFinal answer")
    }
}
