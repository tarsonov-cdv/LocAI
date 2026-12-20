import Foundation
import Observation

@MainActor
@Observable
final class ToolCoordinator {
    var pendingCommand: PendingCommand?
    var isRunningCommand = false
    var isSearchingWeb = false
    var webStatusKey = "web_search_running"

    @ObservationIgnored private var approvalContinuation: CheckedContinuation<Bool, Never>?

    func executeCommand(_ command: String, settings: AppSettings, contextLength: Int?) async -> String? {
        var approved = true
        if !settings.terminalAutoApprove {
            approved = await requestApproval(for: command)
        }
        if Task.isCancelled { return nil }
        guard approved else {
            return "<terminal_output status=\"denied\">The user declined to run this command. Do not retry it. Continue without it, or ask the user how to proceed.</terminal_output>"
        }

        isRunningCommand = true
        defer { isRunningCommand = false }
        let outputBudget = max(1_000, min(8_000, contextLength ?? 4_096))
        let result = await TerminalService.run(
            command: command,
            workingDirectory: settings.terminalWorkingDirectoryURL,
            timeout: TimeInterval(settings.terminalTimeoutSeconds),
            maxOutputBytes: outputBudget
        )
        if Task.isCancelled { return nil }
        return result.forModel
    }

    func executeWebSearch(_ query: String, settings: AppSettings) async -> String? {
        guard !Task.isCancelled else { return nil }
        isSearchingWeb = true
        webStatusKey = "web_search_running"
        defer { isSearchingWeb = false }

        do {
            let result = try await InternetSearchService.shared.search(query)
            return Task.isCancelled ? nil : result
        } catch {
            if Task.isCancelled { return nil }
            return "<web_search_results>Search failed: \(error.localizedDescription). Continue using existing knowledge and tell the user the web search failed.</web_search_results>"
        }
    }

    func executeWebFetch(_ rawURL: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        isSearchingWeb = true
        webStatusKey = "web_fetch_running"
        defer { isSearchingWeb = false }

        do {
            let result = try await InternetSearchService.shared.fetchWebsite(rawURL)
            return Task.isCancelled ? nil : result
        } catch {
            if Task.isCancelled { return nil }
            return "<web_page_content>Could not read \(rawURL): \(error.localizedDescription). Continue using existing knowledge and tell the user the page could not be read.</web_page_content>"
        }
    }

    func resolvePendingCommand(approved: Bool) {
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        pendingCommand = nil
        continuation.resume(returning: approved)
    }

    private func requestApproval(for command: String) async -> Bool {
        await withCheckedContinuation { continuation in
            approvalContinuation = continuation
            pendingCommand = PendingCommand(command: command)
        }
    }
}
