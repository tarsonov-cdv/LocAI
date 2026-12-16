import SwiftUI

struct ChatView: View {
    @FocusState private var inputFocused: Bool
    @Environment(AppState.self) private var appState
    @Environment(AppSettings.self) private var settings
    @State private var inputText: String = ""
    @State private var showsHistory = false

    private var inputTokenCount: Int { TokenEstimator.count(inputText) }

    var body: some View {
        @Bindable var appState = appState
        let lang = settings.languageCode

        VStack(spacing: 12) {
            GlassHeader(
                title: Loc.t("app_title", lang: lang),
                subtitle: appState.loadedModelLabel.isEmpty
                    ? Loc.t("no_model_loaded", lang: lang)
                    : "\(Loc.t("loaded_model", lang: lang)) \(appState.loadedModelLabel)"
            )
            tokenCounterBar

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if appState.messages.isEmpty {
                            emptyConversation
                        } else {
                            ForEach(appState.messages) { message in
                                ChatBubble(message: message, lang: lang)
                                    .id(message.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 180, alignment: appState.messages.isEmpty ? .center : .topLeading)
                    .padding(12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture {
                    if inputFocused {
                        inputFocused = false
                        hideKeyboard()
                    }
                }
                .onChange(of: appState.messages.last?.content) {
                    if let lastID = appState.messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            scrollProxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: appState.messages.last?.thinking) {
                    if let lastID = appState.messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            scrollProxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
            .staticBlurPanel(cornerRadius: 18)

            terminalPanel
        }
        .padding(16)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            inputBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
        }
        .sheet(isPresented: $showsHistory) {
            ChatHistoryView()
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 12) {
            Image(systemName: appState.backend == nil ? "shippingbox" : "bubble.left.and.text.bubble.right")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Color.accentColor)
                .frame(width: 68, height: 68)
                .background(Color.accentColor.opacity(0.10), in: Circle())

            Text(appState.backend == nil
                 ? Loc.t("no_model_loaded", lang: settings.languageCode)
                 : Loc.t("app_title", lang: settings.languageCode))
                .font(.headline)

        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    /// Approval prompt for a command the model wants to run, or a "running" hint.
    @ViewBuilder
    private var terminalPanel: some View {
        let lang = settings.languageCode
        if let pending = appState.pendingCommand {
            GlassCard(title: Loc.t("terminal_approval_title", lang: lang), tint: .orange) {
                ScrollView(.vertical) {
                    Text(pending.command)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                HStack {
                    GlassActionButton(
                        title: Loc.t("terminal_run", lang: lang),
                        systemImage: "play.fill",
                        prominent: true
                    ) {
                        appState.resolvePendingCommand(approved: true)
                    }
                    GlassActionButton(
                        title: Loc.t("terminal_deny", lang: lang),
                        systemImage: "xmark"
                    ) {
                        appState.resolvePendingCommand(approved: false)
                    }
                }
            }
        } else if appState.isRunningCommand || appState.isSearchingWeb {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Loc.t(appState.isSearchingWeb ? appState.webStatusKey : "terminal_running", lang: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
    }

    /// Total tokens committed to the conversation so far vs. the loaded
    /// model's context window, plus how many tokens the draft in the
    /// input box would add.
    private var tokenCounterBar: some View {
        HStack(spacing: 12) {
            Label {
                if let contextLength = appState.contextLength {
                    Text("\(appState.totalTokenCount) / \(contextLength)")
                } else {
                    Text("\(appState.totalTokenCount)")
                }
            } icon: {
                Image(systemName: "number")
            }
            .font(.caption)
            .foregroundStyle(tokenBarColor)

            if !inputText.isEmpty {
                Text("+\(inputTokenCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if appState.archivedMessageCount > 0 {
                Button {
                    showsHistory = true
                } label: {
                    Label(Loc.t("chat_history", lang: settings.languageCode), systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
    }

    private var tokenBarColor: Color {
        guard let contextLength = appState.contextLength, contextLength > 0 else { return .secondary }
        let ratio = Double(appState.totalTokenCount + inputTokenCount) / Double(contextLength)
        if ratio >= 0.95 { return .red }
        if ratio >= 0.75 { return .orange }
        return .secondary
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(
                Loc.t("send", lang: settings.languageCode),
                text: $inputText,
                axis: .vertical
            )
            .lineLimit(1...4)
            .textFieldStyle(.plain)
            .focused($inputFocused)
            .dismissKeyboardOnRetap(isFocused: inputFocused) {
                inputFocused = false
                hideKeyboard()
            }
            .padding(12)
            .staticBlurPanel(cornerRadius: 14)
            .dismissKeyboardOnRetap(isFocused: inputFocused) {
                inputFocused = false
                hideKeyboard()
            }
            .onSubmit(sendMessage)

            VStack(spacing: 8) {
                HStack {
                    Button {
                        if appState.isGenerating {
                            appState.stopGeneration()
                        } else {
                            sendMessage()
                        }
                    } label: {
                        Image(systemName: appState.isGenerating ? "stop.fill" : "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(appState.backend == nil && !appState.isGenerating ? Color.secondary : Color.accentColor, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.backend == nil && !appState.isGenerating)
                    .accessibilityLabel(Loc.t(appState.isGenerating ? "stop" : "send", lang: settings.languageCode))
                }

                if !appState.messages.isEmpty {
                    Button(role: .destructive) {
                        appState.clearChat(settings: settings)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Loc.t("clear_chat", lang: settings.languageCode))
                }
            }
        }
    }

    private func sendMessage() {
        guard appState.backend != nil else { return }
        guard !appState.isGenerating else { return }
    
        let text = inputText
        inputText = ""
        inputFocused = false
        appState.send(text: text, settings: settings)
    }
}

struct ChatBubble: View {
    let message: ChatMessage
    let lang: String
    @State private var isThinkingExpanded = false

    var isUser: Bool { message.role == .user }
    var isToolResult: Bool { message.kind == .toolResult }

    var body: some View {
        if isToolResult {
            toolResultBubble
        } else {
            messageBubble
        }
    }

    /// Terminal output sent back to the model: monospaced, full width, not a "You" bubble.
    private var toolResultBubble: some View {
        let isWebResult = message.content.hasPrefix("<web_search_results")
            || message.content.hasPrefix("<web_page_content")
        return VStack(alignment: .leading, spacing: 4) {
            Label(
                Loc.t(isWebResult ? "web_sources" : "terminal_output_title", lang: lang),
                systemImage: isWebResult ? "globe" : "terminal"
            )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(message.content)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .staticBlurPanel(cornerRadius: 16, tint: isWebResult ? .blue : .orange)
    }

    private var messageBubble: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(message.role == .user ? "You" : "Assistant")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !message.isStreaming && !message.content.isEmpty {
                        Text("· \(TokenEstimator.count(message.content)) tok")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                if let thinking = message.thinking, !thinking.isEmpty {
                    DisclosureGroup(isExpanded: $isThinkingExpanded) {
                        Text(thinking)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text(Loc.t("thinking", lang: lang))
                            .font(.caption.weight(.medium))
                    }
                    .tint(.secondary)
                }
                Text(message.content.isEmpty && message.isStreaming ? "…" : message.content)
                    .textSelection(.enabled)
            }
            .padding(12)
            .staticBlurPanel(cornerRadius: 16, tint: isUser ? .accentColor : nil)
            if !isUser { Spacer(minLength: 40) }
        }
    }
}
