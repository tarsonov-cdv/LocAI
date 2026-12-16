import Foundation
import Testing
@testable import LocAI

@MainActor
struct InternetSearchToolTests {

    // MARK: - <web_fetch> detection

    @Test func findsCompleteFetchBlockAndItsEnd() throws {
        let text = "Let me check. <web_fetch>https://example.com/page</web_fetch> trailing"
        let found = try #require(InternetSearchTool.firstFetch(in: text))
        #expect(found.url == "https://example.com/page")
        #expect(String(text[found.end...]) == " trailing")
    }

    @Test func ignoresUnfinishedFetchBlock() {
        #expect(InternetSearchTool.firstFetch(in: "<web_fetch>https://exa") == nil)
    }

    @Test func ignoresEmptyFetchBlock() {
        #expect(InternetSearchTool.firstFetch(in: "<web_fetch>   </web_fetch>") == nil)
    }

    @Test func earliestFetchAliasWins() throws {
        let text = "<read_website>https://b.example</read_website> <web_fetch>https://a.example</web_fetch>"
        let found = try #require(InternetSearchTool.firstFetch(in: text))
        #expect(found.url == "https://b.example")
    }

    // MARK: - URL validation

    @Test func addsHTTPSSchemeToBareDomains() {
        #expect(InternetSearchService.validatedPublicURL(from: "example.com/page")?.absoluteString == "https://example.com/page")
    }

    @Test func stripsWrappingBracketsAndQuotes() {
        #expect(InternetSearchService.validatedPublicURL(from: "<https://example.com>")?.host == "example.com")
        #expect(InternetSearchService.validatedPublicURL(from: "\"https://example.com\"")?.host == "example.com")
    }

    @Test func rejectsNonWebSchemes() {
        #expect(InternetSearchService.validatedPublicURL(from: "ftp://example.com") == nil)
        #expect(InternetSearchService.validatedPublicURL(from: "file:///etc/passwd") == nil)
        #expect(InternetSearchService.validatedPublicURL(from: "javascript:alert(1)") == nil)
    }

    @Test func rejectsLocalAndPrivateHosts() {
        let blocked = [
            "http://localhost:8080",
            "http://127.0.0.1/",
            "http://192.168.1.10/admin",
            "http://10.0.0.5/",
            "http://172.20.0.1/",
            "http://169.254.169.254/latest/meta-data",
            "http://printer.local/"
        ]
        for raw in blocked {
            #expect(InternetSearchService.validatedPublicURL(from: raw) == nil, "\(raw) should be rejected")
        }
    }

    @Test func allowsPublicHostsNextToPrivateRanges() {
        #expect(InternetSearchService.validatedPublicURL(from: "http://172.32.0.1/") != nil)
        #expect(InternetSearchService.validatedPublicURL(from: "https://8.8.8.8/") != nil)
        #expect(InternetSearchService.validatedPublicURL(from: "https://fcbarcelona.com/") != nil)
    }

    // MARK: - Page text extraction

    @Test func extractsReadableTextWithoutScriptsAndTags() {
        let html = """
        <html><head><title>Title</title><script>var secret = 1;</script></head>
        <body><p>Hello <b>world</b></p><p>Second paragraph</p></body></html>
        """
        let text = InternetSearchService.extractReadableText(from: html, contentType: "text/html")
        #expect(text.contains("Hello world"))
        #expect(text.contains("Second paragraph"))
        #expect(!text.contains("secret"))
        #expect(!text.contains("<"))
    }

    @Test func plainTextPassesThroughUnchanged() {
        #expect(InternetSearchService.extractReadableText(from: "just text", contentType: "text/plain") == "just text")
    }
}
