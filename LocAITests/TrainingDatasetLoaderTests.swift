import Testing
import Foundation
@testable import LocAI

// REQUIRES one change in LoRATrainingManager.swift:
//   nonisolated private enum TrainingDatasetLoader  ->  nonisolated enum TrainingDatasetLoader
// (`private` hides the type from @testable import.)

@MainActor
struct TrainingDatasetLoaderTests {

    private func load(_ name: String, _ contents: String, systemPrompt: String? = nil) throws -> [String] {
        let url = try TestSupport.makeTempFile(name, contents: contents)
        return try TrainingDatasetLoader.load(url: url, systemPrompt: systemPrompt)
    }

    // MARK: messages (chat) format

    @Test func messagesBecomeOneChatMLExample() throws {
        let line = #"{"messages":[{"role":"user","content":"hi"},{"role":"assistant","content":"hello"}]}"#
        let result = try load("d.jsonl", line)
        #expect(result == ["<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\nhello<|im_end|>"])
    }

    @Test func multiTurnConversationStaysInOneExample() throws {
        let line = #"{"messages":[{"role":"user","content":"a"},{"role":"assistant","content":"b"},{"role":"user","content":"c"},{"role":"assistant","content":"d"}]}"#
        let result = try load("d.jsonl", line)
        #expect(result.count == 1)
        #expect(result[0].components(separatedBy: "<|im_end|>").count - 1 == 4)
    }

    @Test func systemPromptIsPrependedWhenMissing() throws {
        let line = #"{"messages":[{"role":"user","content":"hi"},{"role":"assistant","content":"yo"}]}"#
        let result = try load("d.jsonl", line, systemPrompt: "Be brief.")
        #expect(result[0].hasPrefix("<|im_start|>system\nBe brief.<|im_end|>\n<|im_start|>user"))
    }

    @Test func existingSystemMessageIsNotDuplicated() throws {
        let line = #"{"messages":[{"role":"system","content":"own"},{"role":"user","content":"hi"},{"role":"assistant","content":"yo"}]}"#
        let result = try load("d.jsonl", line, systemPrompt: "Be brief.")
        #expect(result[0].contains("own"))
        #expect(!result[0].contains("Be brief."))
    }

    @Test func unknownRolesAndEmptyContentAreDropped() throws {
        let line = #"{"messages":[{"role":"tool","content":"x"},{"role":"user","content":""},{"role":"user","content":"hi"},{"role":"assistant","content":"yo"}]}"#
        let result = try load("d.jsonl", line)
        #expect(result == ["<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\nyo<|im_end|>"])
    }

    @Test func conversationWithNoValidMessagesIsSkipped() throws {
        let line = #"{"messages":[{"role":"tool","content":"x"}]}"#
        #expect(try load("d.jsonl", line).isEmpty)
    }

    @Test func cyrillicAndMultilineContentSurvive() throws {
        let line = #"{"messages":[{"role":"user","content":"Привіт\nЯк справи?"},{"role":"assistant","content":"Нормально"}]}"#
        let result = try load("d.jsonl", line)
        #expect(result[0].contains("Привіт\nЯк справи?"))
        #expect(result[0].contains("Нормально"))
    }

    // MARK: other schemas

    @Test func promptCompletion() throws {
        let result = try load("d.jsonl", #"{"prompt":"q","completion":"a"}"#)
        #expect(result == ["<|im_start|>user\nq<|im_end|>\n<|im_start|>assistant\na<|im_end|>"])
    }

    @Test func questionAnswer() throws {
        let result = try load("d.jsonl", #"{"question":"q","answer":"a"}"#)
        #expect(result == ["<|im_start|>user\nq<|im_end|>\n<|im_start|>assistant\na<|im_end|>"])
    }

    @Test func alpacaJoinsInstructionAndInput() throws {
        let result = try load("d.jsonl", #"{"instruction":"Translate","input":"hello","output":"привіт"}"#)
        #expect(result == ["<|im_start|>user\nTranslate\nhello<|im_end|>\n<|im_start|>assistant\nпривіт<|im_end|>"])
    }

    @Test func alpacaWithoutInputUsesInstructionOnly() throws {
        let result = try load("d.jsonl", #"{"instruction":"Say hi","output":"hi"}"#)
        #expect(result == ["<|im_start|>user\nSay hi<|im_end|>\n<|im_start|>assistant\nhi<|im_end|>"])
    }

    @Test func inputOutput() throws {
        let result = try load("d.jsonl", #"{"input":"q","output":"a"}"#)
        #expect(result == ["<|im_start|>user\nq<|im_end|>\n<|im_start|>assistant\na<|im_end|>"])
    }

    @Test func plainTextField() throws {
        #expect(try load("d.jsonl", #"{"text":"just text"}"#) == ["just text"])
        #expect(try load("d.jsonl", #"{"text":""}"#).isEmpty)
    }

    // MARK: file formats

    @Test func jsonlSkipsMalformedLines() throws {
        let contents = """
        {"text":"one"}
        {broken json
        {"text":"two"}
        """
        #expect(try load("d.jsonl", contents) == ["one", "two"])
    }

    @Test func jsonlIgnoresBlankLines() throws {
        let contents = "{\"text\":\"one\"}\n\n\n{\"text\":\"two\"}\n"
        #expect(try load("d.jsonl", contents) == ["one", "two"])
    }

    @Test func jsonArrayOfStringsDropsEmptyOnes() throws {
        #expect(try load("d.json", #"["a","","b"]"#) == ["a", "b"])
    }

    @Test func jsonWrapperKeysDataAndExamples() throws {
        #expect(try load("d.json", #"{"data":[{"text":"a"},{"text":"b"}]}"#) == ["a", "b"])
        #expect(try load("d.json", #"{"examples":["x","y"]}"#) == ["x", "y"])
    }

    @Test func jsonArrayLoadsEveryElement() throws {
        #expect(try load("d.json", #" [{"text":"a"},{"text":"b"},{"text":"c"}] "#) == ["a", "b", "c"])
    }

    @Test func txtIsOneExamplePerNonEmptyLine() throws {
        #expect(try load("d.txt", "first\n\nsecond\nthird\n") == ["first", "second", "third"])
    }

    @Test func extensionIsCaseInsensitive() throws {
        #expect(try load("d.JSONL", #"{"text":"x"}"#) == ["x"])
    }

    @Test func unsupportedExtensionThrows() throws {
        #expect(throws: LoRATrainingError.self) {
            _ = try load("d.csv", "a,b")
        }
    }

    @Test func invalidWholeJSONThrows() throws {
        #expect(throws: (any Error).self) {
            _ = try load("d.json", "{not json")
        }
    }

    @Test func unrecognisedSchemaYieldsNoExamples() throws {
        #expect(try load("d.jsonl", #"{"foo":"bar"}"#).isEmpty)
    }
}
