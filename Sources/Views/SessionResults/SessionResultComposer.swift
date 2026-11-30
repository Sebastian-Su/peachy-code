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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let output {
                HStack(alignment: .top, spacing: 8) {
                    ScrollView {
                        Text(output)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                    VStack(spacing: 6) {
                        Button {
                            copy(output)
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        }
                        .help(t("result_composer.copy"))
                        .accessibilityLabel(t("result_composer.copy"))
                        Button {
                            self.output = nil
                            error = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .help(t("result_composer.close"))
                        .accessibilityLabel(t("result_composer.close"))
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 44, maxHeight: 110)
                if text.isEmpty {
                    Text(t("result_composer.placeholder"))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(8)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
            HStack(spacing: 6) {
                ForEach(SessionResultPlugin.ComposerAction.allCases) { item in
                    Toggle(title(item), isOn: Binding(get: { action == item }, set: { if $0 { action = item } }))
                        .toggleStyle(.button)
                        .controlSize(.small)
                }
                Spacer()
                if isRunning { ProgressView().controlSize(.small) }
                // ⌘↩ rather than ↩: Return also confirms an input method's candidate.
                Button(t("result_composer.send"), action: send)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isRunning || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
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
