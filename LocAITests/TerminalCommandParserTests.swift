import Testing
@testable import LocAI

@MainActor
struct TerminalCommandParserTests {

    @Test func findsFirstCompleteBlock() throws {
        let text = "Sure, checking. <terminal>ls -la</terminal> and then more text"
        let result = try #require(TerminalCommandParser.firstCommand(in: text))
        #expect(result.command == "ls -la")
        // `end` points right after the closing tag, so the invented output can be cut off.
        #expect(String(text[result.end...]) == " and then more text")
    }

    @Test func returnsNilWithoutTags() {
        #expect(TerminalCommandParser.firstCommand(in: "just an answer") == nil)
    }

    @Test func returnsNilForUnclosedBlock() {
        // Streaming output: the closing tag has not arrived yet.
        #expect(TerminalCommandParser.firstCommand(in: "<terminal>ls -la") == nil)
    }

    @Test func returnsNilForEmptyCommand() {
        #expect(TerminalCommandParser.firstCommand(in: "<terminal>   \n </terminal>") == nil)
    }

    @Test func usesTheFirstOfTwoBlocks() throws {
        let text = "<terminal>pwd</terminal> output <terminal>rm -rf x</terminal>"
        let result = try #require(TerminalCommandParser.firstCommand(in: text))
        #expect(result.command == "pwd")
    }

    @Test func stripsCodeFence() {
        #expect(TerminalCommandParser.clean("```bash\nls\n```") == "ls")
        #expect(TerminalCommandParser.clean("```\nls -la\n```") == "ls -la")
    }

    @Test func stripsFenceInsideTags() throws {
        let text = "<terminal>\n```sh\ndf -h\n```\n</terminal>"
        let result = try #require(TerminalCommandParser.firstCommand(in: text))
        #expect(result.command == "df -h")
    }

    @Test func stripsLeadingDollarOnSingleLine() {
        #expect(TerminalCommandParser.clean("$ ls") == "ls")
    }

    @Test func keepsDollarOnMultilineCommands() {
        let raw = "$ echo a\necho b"
        #expect(TerminalCommandParser.clean(raw) == raw)
    }

    @Test func plainCommandIsOnlyTrimmed() {
        #expect(TerminalCommandParser.clean("  ls -la \n") == "ls -la")
    }
}
