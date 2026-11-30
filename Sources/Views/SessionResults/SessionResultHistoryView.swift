import AppKit
import SwiftUI

struct SessionResultHistoryView: View {
    let store: SessionResultStore
    let sessionStore: SessionStore
    let plugin: SessionResultPlugin

    @State private var selectedID: SessionResultThread.ID?
    @State private var reports: [SessionResultReport] = []
    @State private var atBottom = true
    @State private var scrollToBottomRequest = 0

    private var threads: [SessionResultThread] { SessionResultThread.threads(from: store.entries) }
    private var selectedThread: SessionResultThread? { threads.first { $0.id == selectedID } }

    var body: some View {
        Group {
            if store.entries.isEmpty {
                VStack(spacing: 0) {
                    ContentUnavailableView(
                        t(store.historyUnavailable ? "result_hook.history_unavailable" : "result_hook.history_empty"),
                        systemImage: "doc.text"
                    )
                    Divider()
                    SessionResultComposer(plugin: plugin, agent: nil)
                }
            } else {
                HSplitView {
                    List(selection: $selectedID) {
                        ForEach(threads) { thread in
                            row(thread).tag(thread.id)
                        }
                    }
                    .frame(minWidth: 190, idealWidth: 245, maxWidth: 360)

                    VStack(spacing: 0) {
                        Group {
                            if let thread = selectedThread, let first = reports.first,
                               first.source.sessionID == thread.sessionID, first.source.agent == thread.agent {
                                threadDetail(thread)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(maxHeight: .infinity)
                        Divider()
                        SessionResultComposer(plugin: plugin, agent: selectedThread?.agent)
                    }
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: store.navigation) {
            await store.refresh()
            guard !Task.isCancelled else { return }
            let threads = threads
            selectedID = store.navigation?.reportID.flatMap { SessionResultThread.thread(containing: $0, in: threads)?.id }
                ?? threads.first?.id
        }
        .onChange(of: threads.map(\.id)) { _, ids in
            if selectedID.map({ !ids.contains($0) }) ?? true {
                selectedID = ids.first
            }
        }
        // Reloads when another session is picked or a new result arrives in this one.
        .task(id: selectedThread?.entries.map(\.id)) {
            var loaded: [SessionResultReport] = []
            for entry in selectedThread?.entries ?? [] {
                if let report = await store.report(id: entry.id) { loaded.append(report) }
                if Task.isCancelled { return }
            }
            reports = loaded
        }
    }

    private func row(_ thread: SessionResultThread) -> some View {
        let latest = thread.latestEntry
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: thread.agent.sfSymbol)
                .foregroundStyle(thread.agent.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(thread.title ?? latest.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(latest.label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(thread.latest, format: .dateTime.month().day().hour().minute())
                    if thread.entries.count > 1 {
                        Text(String(format: t("result_hook.thread_count"), thread.entries.count))
                    }
                }
                .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(.vertical, 3)
    }

    private func threadDetail(_ thread: SessionResultThread) -> some View {
        let latest = thread.latestEntry
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(thread.title ?? latest.label)
                        .font(.headline)
                    Text(latest.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(thread.sessionID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                if let session = sessionStore.sessions.first(where: { $0.id == thread.sessionID && $0.agentSource == thread.agent }) {
                    Button {
                        IDETerminalFocus.focusSession(session)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .help(t("result_hook.open_source"))
                    .accessibilityLabel(t("result_hook.open_source"))
                }
                if let newest = reports.last {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(newest.markdown, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help(t("result_hook.copy_latest"))
                    .accessibilityLabel(t("result_hook.copy_latest"))
                }
            }
            .padding()
            Divider()
            ReportTextView(
                items: reports.map {
                    .init(time: $0.source.receivedAt.formatted(.dateTime.month().day().hour().minute()), markdown: $0.markdown)
                },
                scrollToBottomRequest: scrollToBottomRequest,
                onBottomChange: { atBottom = $0 }
            )
            .id(thread.id)
            .overlay(alignment: .bottom) {
                if !atBottom {
                    Button {
                        scrollToBottomRequest += 1
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .background(.regularMaterial, in: Circle())
                            .overlay(Circle().stroke(.separator))
                            .shadow(radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 12)
                    .help(t("result_hook.scroll_bottom"))
                    .accessibilityLabel(t("result_hook.scroll_bottom"))
                }
            }
            .onAppear { atBottom = true }
        }
    }
}
