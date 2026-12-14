import SwiftUI
#if os(iOS)
import UIKit
#endif

struct SettingsView: View {
    @Environment(AppSettings.self) private var settingsEnv
    @Environment(ModelManager.self) private var modelManager
    @Environment(AppState.self) private var appState
    @FocusState private var systemPromptFocused: Bool
    @FocusState private var terminalWorkdirFocused: Bool

    var body: some View {
        @Bindable var settings = settingsEnv
        let lang = settings.languageCode

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassHeader(title: Loc.t("tab_settings", lang: lang), subtitle: nil)

                GlassActionButton(
                    title: Loc.t("hide_keyboard", lang: lang),
                    systemImage: "keyboard.chevron.compact.down"
                ) {
                    hideKeyboard()
                }

                GlassCard(title: "Profiles") {
                    Picker("Active profile", selection: Binding(
                        get: { appState.activeProfileID },
                        set: { appState.activateProfile($0, settings: settingsEnv) }
                    )) {
                        ForEach(appState.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }
                    TextField("Profile name", text: Binding(
                        get: { appState.activeProfile.name },
                        set: { appState.renameActiveProfile($0) }
                    ))
                    Text("Model: \\(profileModelName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        GlassActionButton(title: "New profile", systemImage: "plus") {
                            appState.createProfile(settings: settingsEnv)
                        }
                        GlassActionButton(
                            title: "Delete profile",
                            systemImage: "trash",
                            isDisabled: appState.profiles.count <= 1
                        ) {
                            appState.deleteActiveProfile(settings: settingsEnv)
                        }
                    }
                }

                GlassCard(title: Loc.t("max_memory", lang: lang)) {
                    HStack {
                        Slider(value: $settings.budgetGB, in: memoryBudgetRange, step: 0.5)
                        Text(String(format: "%.1f GB", settings.budgetGB)).monospacedDigit().frame(width: 70)
                    }
                    Toggle(Loc.t("force_swap", lang: lang), isOn: $settings.forceSwap)
                }

                GlassCard(title: "Generation") {
                    generationSlider(title: "Temperature", value: $settings.temperature, range: 0...2, step: 0.05)
                    generationSlider(title: "Top P", value: $settings.topP, range: 0...1, step: 0.01)
                    generationSlider(title: "Top K", value: $settings.topK, range: 1...100, step: 1, decimals: 0)
                    generationSlider(title: "Repetition penalty", value: $settings.repetitionPenalty, range: 1...2, step: 0.05)
                }

                GlassCard(title: Loc.t("context_window", lang: lang)) {
                    Picker(Loc.t("context_window", lang: lang), selection: $settings.contextLengthOverride) {
                        Text(Loc.t("context_auto", lang: lang)).tag(Int?.none)
                        ForEach([2_048, 4_096, 8_192, 16_384, 32_768], id: \.self) { length in
                            Text(length.formatted()).tag(Int?.some(length))
                        }
                    }
                    Text(Loc.t("context_memory_note", lang: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                GlassCard(title: Loc.t("system_prompt_frame", lang: lang)) {
                    if let adapter = appState.loadedAdapter,
                       let adapterPrompt = adapter.metadata.systemPrompt,
                       !adapterPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .foregroundStyle(Color.accentColor)
                            Text(String(format: Loc.t("adapter_prompt_active_note", lang: lang), adapter.displayName))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    TextEditor(text: Binding(
                        get: { settings.systemPrompt },
                        set: {
                            settings.systemPrompt = $0
                            appState.updateActiveProfilePrompt($0)
                        }
                    ))
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .staticBlurPanel(cornerRadius: 12)
                        .focused($systemPromptFocused)
                        .dismissKeyboardOnRetap(isFocused: systemPromptFocused) {
                            hideKeyboard()
                        }

                    GlassActionButton(
                        title: Loc.t("hide_keyboard", lang: lang),
                        systemImage: "keyboard.chevron.compact.down"
                    ) {
                        hideKeyboard()
                    }
                }

                terminalCard(lang: lang)

                GlassCard(title: Loc.t("semantic_memory", lang: lang)) {
                    Toggle(Loc.t("semantic_memory_enabled", lang: lang), isOn: $settings.semanticMemoryEnabled)
                    Text(String(format: Loc.t("semantic_memory_count", lang: lang), appState.semanticMemoryCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    GlassActionButton(
                        title: Loc.t("clear_semantic_memory", lang: lang),
                        systemImage: "trash",
                        isDisabled: appState.semanticMemoryCount == 0
                    ) {
                        appState.clearSemanticMemory()
                    }
                }

                GlassCard(title: Loc.t("select_language", lang: lang)) {
                    Picker(Loc.t("select_language", lang: lang), selection: $settings.languageCode) {
                        ForEach(Loc.languages, id: \.code) { entry in
                            Text(entry.name).tag(entry.code)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                GlassCard(title: Loc.t("models_folder", lang: lang)) {
                    Text(settings.modelsBaseDir.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text(String(format: Loc.t("free_disk", lang: lang), modelManager.freeDiskGB(at: settings.modelsBaseDir)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #if os(macOS)
                    GlassActionButton(title: "Choose…", systemImage: "folder", action: chooseFolder)
                    #endif
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDismissToolbar(lang: lang) {
            systemPromptFocused = false
            terminalWorkdirFocused = false
        }
    }

    private var profileModelName: String {
        guard let path = appState.activeProfile.modelPath else { return "None" }
        return modelManager.localModels.first(where: { $0.path.path == path })?.displayName ?? "Unavailable"
    }

    private func hideKeyboard() {
        systemPromptFocused = false
        terminalWorkdirFocused = false
        KeyboardHelper.hideKeyboard()
    }

    /// Terminal access for the models. macOS only: iOS apps cannot spawn processes.
    @ViewBuilder
    private func terminalCard(lang: String) -> some View {
        @Bindable var settings = settingsEnv
        GlassCard(title: Loc.t("terminal_access", lang: lang), tint: settings.terminalEnabled ? .orange : nil) {
            #if os(macOS)
            Toggle(Loc.t("terminal_enable", lang: lang), isOn: $settings.terminalEnabled)
            if settings.terminalEnabled {
                Toggle(Loc.t("terminal_auto_approve", lang: lang), isOn: $settings.terminalAutoApprove)
                if settings.terminalAutoApprove {
                    Text(Loc.t("terminal_auto_warning", lang: lang))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                LabeledContent(Loc.t("terminal_workdir", lang: lang)) {
                    TextField("~", text: $settings.terminalWorkingDirectory)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.plain)
                        .focused($terminalWorkdirFocused)
                        .dismissKeyboardOnRetap(isFocused: terminalWorkdirFocused) {
                            terminalWorkdirFocused = false
                            hideKeyboard()
                        }
                }
                Stepper(
                    String(format: Loc.t("terminal_timeout", lang: lang), settings.terminalTimeoutSeconds),
                    value: $settings.terminalTimeoutSeconds, in: 5...300, step: 5
                )
                Stepper(
                    String(format: Loc.t("terminal_max_steps", lang: lang), settings.terminalMaxSteps),
                    value: $settings.terminalMaxSteps, in: 1...15
                )
                if TerminalService.isSandboxed {
                    Text(Loc.t("terminal_sandbox_note", lang: lang))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            #else
            Text(Loc.t("terminal_ios_note", lang: lang))
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        }
    }

    private func generationSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        decimals: Int = 2
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue.formatted(.number.precision(.fractionLength(decimals))))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private var memoryBudgetRange: ClosedRange<Double> {
        #if os(iOS)
        2...8
        #else
        2...16
        #endif
    }

    #if os(macOS)
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let old = settingsEnv.modelsBaseDir
            try? modelManager.moveModels(from: old, to: url)
            settingsEnv.modelsBaseDir = url
            modelManager.refresh(base: url)
        }
    }
    #endif
}

#if os(macOS)
import AppKit
#endif
