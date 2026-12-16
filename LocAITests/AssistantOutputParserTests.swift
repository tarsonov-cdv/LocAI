import Foundation
import Testing
@testable import LocAI

@MainActor
struct AssistantOutputParserTests {

    @Test func textWithoutTagsPassesThrough() {
        #expect(AssistantOutputParser.visibleResponse(from: "Hello") == "Hello")
    }

    @Test func visibleResponseDropsThinkBlock() {
        let text = "<think>plan the answer</think>\n\nAnswer"
        let visible = AssistantOutputParser.visibleResponse(from: text)
        #expect(visible.trimmingCharacters(in: .whitespacesAndNewlines) == "Answer")
    }

    @Test func emptyThinkBlockLeavesAnswerOnly() {
        #expect(AssistantOutputParser.visibleResponse(from: "<think></think>Answer") == "Answer")
    }

    @Test func unfinishedThinkBlockYieldsNoVisibleText() {
        // Generation cut off by the token budget in the middle of reasoning.
        #expect(AssistantOutputParser.visibleResponse(from: "<think>still reasoning").isEmpty)
    }

    @Test func tagsSplitAcrossChunksAreRecognised() {
        var parser = AssistantOutputParser()
        var response = ""
        var thinking = ""
        for piece in ["<thi", "nk>pl", "an</th", "ink>Ans", "wer"] {
            let chunk = parser.append(piece)
            response += chunk.response
            thinking += chunk.thinking
        }
        let rest = parser.finish()
        response += rest.response
        thinking += rest.thinking

        #expect(response == "Answer")
        #expect(thinking == "plan")
    }
}
