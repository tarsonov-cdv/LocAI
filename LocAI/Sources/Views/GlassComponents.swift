import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Shared low-overhead visual language for the whole app using static
/// SwiftUI materials and standard controls.
struct GlassCard<Content: View>: View {
    var title: String? = nil
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .padding(16)
        .staticBlurPanel(cornerRadius: 18, tint: tint)
    }
}

/// Standard action button wrapper used across the app.
struct GlassActionButton: View {
    let title: String
    var systemImage: String? = nil
    var prominent: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .padding(.horizontal, 4)
        }
        .standardActionStyle(prominent: prominent)
        .disabled(isDisabled)
    }
}

/// Page header used at the top of each tab.
struct GlassHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.largeTitle.bold())
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .staticBlurPanel(cornerRadius: 20)
    }
}

struct StaticBackdrop: View {
    var body: some View {
        platformBackground
            .ignoresSafeArea()
    }

    private var platformBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(.systemBackground)
        #endif
    }
}

extension View {
    func staticBlurPanel(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    if let tint {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tint.opacity(0.08))
                    }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(.separator.opacity(0.35), lineWidth: 1)
        }
    }

    @ViewBuilder
    func standardActionStyle(prominent: Bool) -> some View {
        if prominent {
            self
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// Dismisses the keyboard / clears focus if the view is tapped while already focused.
    func dismissKeyboardOnRetap(isFocused: Bool, onDismiss: @escaping () -> Void) -> some View {
        modifier(DismissKeyboardOnRetapModifier(isFocused: isFocused, onDismiss: onDismiss))
    }

    /// Resigns the active keyboard / first responder on iOS and macOS.
    func hideKeyboard() {
        KeyboardHelper.hideKeyboard()
    }

    /// Standard keyboard dismiss toolbar item on iOS.
    @ViewBuilder
    func keyboardDismissToolbar(lang: String, onDismiss: (() -> Void)? = nil) -> some View {
        #if os(iOS)
        self.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    onDismiss?()
                    KeyboardHelper.hideKeyboard()
                } label: {
                    Label(Loc.t("hide_keyboard", lang: lang), systemImage: "keyboard.chevron.compact.down")
                }
            }
        }
        #else
        self
        #endif
    }
}

/// Helper for resigning keyboard / first responder across platforms.
enum KeyboardHelper {
    static func hideKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #elseif os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
    }
}

/// Modifier that closes the keyboard if an already-focused text input is tapped again.
struct DismissKeyboardOnRetapModifier: ViewModifier {
    let isFocused: Bool
    let onDismiss: () -> Void
    @State private var lastFocusTime: TimeInterval = 0

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                TapGesture().onEnded {
                    let now = Date().timeIntervalSinceReferenceDate
                    if isFocused && (now - lastFocusTime) >= 0.35 {
                        onDismiss()
                    }
                }
            )
            .onChange(of: isFocused) { _, newValue in
                if newValue {
                    lastFocusTime = Date().timeIntervalSinceReferenceDate
                }
            }
    }
}
