import Foundation

struct AssistantOutputChunk {
    var response = ""
    var thinking = ""
    var webActivity = ""
    var webSearchQuery: String?
    var webFetchURL: String?
}

/// Separates `<think>` blocks (and optionally `<web_search>` / `<web_fetch>` tool blocks)
/// from visible assistant text, including tags split across streamed chunks.
struct AssistantOutputParser {
    private enum State: Equatable {
        case normal
        case thinking
        case webSearch
        case webFetch(openingTag: String, closingTag: String)
    }

    private let parseWebTools: Bool
    private let thinkingOpen = "<think>"
    private let thinkingClose = "</think>"
    private let webTags: [(open: String, close: String, isSearch: Bool)] = [
        ("<web_search>", "</web_search>", true),
        ("<web_fetch>", "</web_fetch>", false),
        ("<read_website>", "</read_website>", false),
        ("<web_read>", "</web_read>", false)
    ]

    private var state: State = .normal
    private var buffer = ""
    private var activeToolBuffer = ""
    private(set) var didStartThinking = false

    init(parseWebTools: Bool = false) {
        self.parseWebTools = parseWebTools
    }

    mutating func append(_ text: String) -> AssistantOutputChunk {
        buffer += text
        return drain(flush: false)
    }

    mutating func finish() -> AssistantOutputChunk {
        drain(flush: true)
    }

    private mutating func drain(flush: Bool) -> AssistantOutputChunk {
        var chunk = AssistantOutputChunk()

        drainLoop: while !buffer.isEmpty {
            switch state {
            case .normal:
                let openingTags = activeOpeningTags()
                if let match = earliestMatch(of: openingTags) {
                    chunk.response += String(buffer[..<match.range.lowerBound])
                    buffer.removeSubrange(..<match.range.upperBound)
                    if match.tag == thinkingOpen {
                        state = .thinking
                        didStartThinking = true
                    } else if let webTag = webTags.first(where: { $0.open == match.tag }) {
                        activeToolBuffer = ""
                        state = webTag.isSearch
                            ? .webSearch
                            : .webFetch(openingTag: webTag.open, closingTag: webTag.close)
                    }
                    continue drainLoop
                }

                if flush {
                    chunk.response += buffer
                    buffer.removeAll(keepingCapacity: false)
                    break drainLoop
                }

                let retainedCount = openingTags.map { longestSuffixMatchingPrefix(of: $0) }.max() ?? 0
                let readyEnd = buffer.index(buffer.endIndex, offsetBy: -retainedCount)
                chunk.response += String(buffer[..<readyEnd])
                buffer = String(buffer[readyEnd...])
                break drainLoop

            case .thinking:
                if let range = buffer.range(of: thinkingClose) {
                    chunk.thinking += String(buffer[..<range.lowerBound])
                    buffer.removeSubrange(..<range.upperBound)
                    state = .normal
                    continue drainLoop
                }

                if flush {
                    chunk.thinking += buffer
                    buffer.removeAll(keepingCapacity: false)
                    break drainLoop
                }

                let retainedCount = longestSuffixMatchingPrefix(of: thinkingClose)
                let readyEnd = buffer.index(buffer.endIndex, offsetBy: -retainedCount)
                chunk.thinking += String(buffer[..<readyEnd])
                buffer = String(buffer[readyEnd...])
                break drainLoop

            case .webSearch:
                let closingTag = "</web_search>"
                if let range = buffer.range(of: closingTag) {
                    activeToolBuffer += String(buffer[..<range.lowerBound])
                    buffer.removeSubrange(..<range.upperBound)
                    let query = activeToolBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    activeToolBuffer = ""
                    if !query.isEmpty {
                        chunk.webSearchQuery = chunk.webSearchQuery ?? query
                        appendActivity("<web_search>\(query)</web_search>", to: &chunk)
                    }
                    state = .normal
                    continue drainLoop
                }

                if flush {
                    activeToolBuffer += buffer
                    buffer.removeAll(keepingCapacity: false)
                    let partial = activeToolBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    activeToolBuffer = ""
                    if !partial.isEmpty {
                        appendActivity("<web_search>\(partial)", to: &chunk)
                    }
                    break drainLoop
                }

                let retainedCount = longestSuffixMatchingPrefix(of: closingTag)
                let readyEnd = buffer.index(buffer.endIndex, offsetBy: -retainedCount)
                activeToolBuffer += String(buffer[..<readyEnd])
                buffer = String(buffer[readyEnd...])
                break drainLoop

            case .webFetch(let openingTag, let closingTag):
                if let range = buffer.range(of: closingTag) {
                    activeToolBuffer += String(buffer[..<range.lowerBound])
                    buffer.removeSubrange(..<range.upperBound)
                    let url = activeToolBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    activeToolBuffer = ""
                    if !url.isEmpty {
                        chunk.webFetchURL = chunk.webFetchURL ?? url
                        appendActivity("<web_fetch>\(url)</web_fetch>", to: &chunk)
                    }
                    state = .normal
                    continue drainLoop
                }

                if flush {
                    activeToolBuffer += buffer
                    buffer.removeAll(keepingCapacity: false)
                    let partial = activeToolBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    activeToolBuffer = ""
                    if !partial.isEmpty {
                        appendActivity("\(openingTag)\(partial)", to: &chunk)
                    }
                    break drainLoop
                }

                let retainedCount = longestSuffixMatchingPrefix(of: closingTag)
                let readyEnd = buffer.index(buffer.endIndex, offsetBy: -retainedCount)
                activeToolBuffer += String(buffer[..<readyEnd])
                buffer = String(buffer[readyEnd...])
                break drainLoop
            }
        }

        if flush && buffer.isEmpty && !activeToolBuffer.isEmpty {
            let partial = activeToolBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            activeToolBuffer = ""
            if !partial.isEmpty {
                switch state {
                case .webSearch:
                    appendActivity("<web_search>\(partial)", to: &chunk)
                case .webFetch(let openingTag, _):
                    appendActivity("\(openingTag)\(partial)", to: &chunk)
                case .normal, .thinking:
                    break
                }
            }
        }

        return chunk
    }

    private func activeOpeningTags() -> [String] {
        if parseWebTools {
            return [thinkingOpen] + webTags.map(\.open)
        }
        return [thinkingOpen]
    }

    private func earliestMatch(of tags: [String]) -> (tag: String, range: Range<String.Index>)? {
        var best: (tag: String, range: Range<String.Index>)?
        for tag in tags {
            guard let range = buffer.range(of: tag) else { continue }
            if best == nil || range.lowerBound < best!.range.lowerBound {
                best = (tag, range)
            }
        }
        return best
    }

    private func longestSuffixMatchingPrefix(of marker: String) -> Int {
        let maximum = min(buffer.count, marker.count - 1)
        guard maximum > 0 else { return 0 }

        for length in stride(from: maximum, through: 1, by: -1) {
            if marker.hasPrefix(String(buffer.suffix(length))) {
                return length
            }
        }
        return 0
    }

    private func appendActivity(_ entry: String, to chunk: inout AssistantOutputChunk) {
        if chunk.webActivity.isEmpty {
            chunk.webActivity = entry
        } else {
            chunk.webActivity += "\n" + entry
        }
    }

    /// The answer text with every <think> block removed. For internal calls
    /// (context summaries, memory extraction) whose output is stored or
    /// re-fed to the model, so reasoning never leaks into it - even from
    /// models that think regardless of the `enable_thinking` flag.
    static func visibleResponse(from text: String) -> String {
        var parser = AssistantOutputParser()
        var response = parser.append(text).response
        response += parser.finish().response
        return response
    }
}
