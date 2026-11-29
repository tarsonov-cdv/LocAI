import Testing
@testable import LocAI

@MainActor
struct TokenEstimatorTests {

    @Test func emptyStringIsZeroTokens() {
        #expect(TokenEstimator.count("") == 0)
    }

    @Test func usesAboutFourCharactersPerToken() {
        // 8 characters, 1 word -> ceil(8 / 4) = 2
        #expect(TokenEstimator.count("abcdefgh") == 2)
        // 9 characters -> rounds up to 3
        #expect(TokenEstimator.count("abcdefghi") == 3)
    }

    @Test func neverEstimatesBelowWordCount() {
        // 9 characters would be 3 tokens by the char rule, but there are 5 words.
        #expect(TokenEstimator.count("a b c d e") == 5)
    }

    @Test func newlinesCountAsWordSeparators() {
        #expect(TokenEstimator.count("a\nb\nc\nd\ne") == 5)
    }

    @Test func messagesAreSummed() {
        let messages = [
            ChatMessage(role: .user, content: "abcdefgh"),      // 2
            ChatMessage(role: .assistant, content: "abcdefghi") // 3
        ]
        #expect(TokenEstimator.count(messages) == 5)
        #expect(TokenEstimator.count([ChatMessage]()) == 0)
    }

    @Test func cyrillicIsCountedByCharacters() {
        // Swift's String.count is in Characters, so Cyrillic is not inflated by UTF-8 bytes.
        #expect(TokenEstimator.count("привіт світ") == 3) // 11 chars -> ceil(2.75) = 3, 2 words
    }
}
