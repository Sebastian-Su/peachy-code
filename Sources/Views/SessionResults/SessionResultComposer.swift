import AppKit
import SwiftUI

/// Typed text in, processed text out, using the result hook's engine. The first action is
/// Chinese to English; the result is shown above the field and copied to the clipboard.
struct SessionResultComposer: View {
    let plugin: SessionResultPlugin
    /// Agent of the selected result; its engine is preferred.
    let agent: AgentSource?

    @State private var text = ""
    @State private var action: SessionResultPlugin.ComposerAction = .chineseToEnglish
    @State private var output: String?
    @State private var error: String?
    @State private var isRunning = false
    @State private var copied = false

    private var canSend: Bool {
        !isRunning && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let output { outputCard(output) }
            if let error {
                Text(error)
                    .font(Constants.body(size: 12))
                    .foregroundColor(Constants.destructiveRed)
                    .padding(.horizontal, 4)
            }
            inputBox
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private func outputCard(_ output: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title(action))
                    .font(Constants.body(size: 11, weight: .semibold))
                    .foregroundColor(Constants.textMuted)
                if copied {
                    Text(t("result_composer.copied"))
                        .font(Constants.body(size: 11))
                        .foregroundColor(Constants.accentText)
                }
                Spacer()
                Button { copy(output) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(ResultIconButtonStyle())
                    .help(t("result_composer.copy"))
                    .accessibilityLabel(t("result_composer.copy"))
                Button {
                    self.output = nil
                    error = nil
                } label: { Image(systemName: "xmark") }
                    .buttonStyle(ResultIconButtonStyle())
                    .help(t("result_composer.close"))
                    .accessibilityLabel(t("result_composer.close"))
            }
            ScrollView {
                Text(output)
                    .font(Constants.body(size: 13))
                    .foregroundColor(Constants.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 96)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Constants.orangePrimarySubtle, in: RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall))
        .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall)
            .strokeBorder(Constants.orangePrimary.opacity(0.2)))
    }

    private var inputBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Return sends. An input method keeps Return while it has a candidate open,
            // so confirming a candidate does not send.
            TextField("", text: $text, prompt: Text(t("result_composer.placeholder")), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Constants.body(size: 13))
                .lineLimit(1...5)
                .onSubmit(send)
            HStack(spacing: 6) {
                ForEach(SessionResultPlugin.ComposerAction.allCases) { item in
                    Button { action = item } label: {
                        Text(title(item))
                            .font(Constants.body(size: 11, weight: .semibold))
                            .foregroundColor(action == item ? Constants.accentText : Constants.textMuted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(action == item ? Constants.orangePrimaryLight : Constants.chip, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if isRunning { ProgressView().controlSize(.small) }
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 26, height: 26)
                        .background(canSend ? Constants.orangePrimary : Constants.textMuted.opacity(0.35), in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .help(t("result_composer.send"))
                .accessibilityLabel(t("result_composer.send"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Constants.surfaceWhite, in: RoundedRectangle(cornerRadius: Constants.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).strokeBorder(Constants.border))
        .shadow(color: Constants.cardShadowColor, radius: Constants.cardShadowRadius, y: Constants.cardShadowY)
    }

    private func title(_ action: SessionResultPlugin.ComposerAction) -> String {
        switch action {
        case .chineseToEnglish: t("result_composer.action.zh_en")
        }
    }

    private func send() {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isRunning else { return }
        isRunning = true
        error = nil
        let action = action
        Task {
            do {
                let result = try await plugin.compose(input, action: action, preferring: agent)
                output = result
                copy(result)
            } catch {
                self.error = SessionResultPlugin.composerErrorMessage(error)
            }
            isRunning = false
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
