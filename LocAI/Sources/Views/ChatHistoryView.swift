import SwiftUI

struct ChatHistoryView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var pageMessages: [ChatMessage] = []
    @State private var pageEndIndex = 0

    private let pageSize = 40

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if pageMessages.isEmpty {
                    ContentUnavailableView(
                        Loc.t("chat_history", lang: settings.languageCode),
                        systemImage: "clock.arrow.circlepath"
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(pageMessages) { message in
                                ChatBubble(message: message, lang: settings.languageCode)
                                    .id(message.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                    }

                    pageControls
                }
            }
            .navigationTitle(Loc.t("chat_history", lang: settings.languageCode))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Loc.t("close", lang: settings.languageCode)) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadPage(endingBefore: appState.archivedMessageCount)
            }
        }
        .frame(minWidth: 320, minHeight: 420)
    }

    private var pageControls: some View {
        let startIndex = max(0, pageEndIndex - pageMessages.count)
        return HStack {
            Button(Loc.t("history_older", lang: settings.languageCode)) {
                loadPage(endingBefore: startIndex)
            }
            .disabled(startIndex == 0)

            Spacer()

            Text("\(startIndex + 1)–\(pageEndIndex) / \(appState.archivedMessageCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            Button(Loc.t("history_newer", lang: settings.languageCode)) {
                loadPage(endingBefore: min(appState.archivedMessageCount, pageEndIndex + pageSize))
            }
            .disabled(pageEndIndex >= appState.archivedMessageCount)
        }
        .padding()
    }

    private func loadPage(endingBefore endIndex: Int) {
        pageEndIndex = endIndex
        pageMessages = appState.historyPage(endingBefore: endIndex, limit: pageSize)
    }
}
