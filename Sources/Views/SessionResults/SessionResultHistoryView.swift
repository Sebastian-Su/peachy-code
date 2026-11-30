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
                    SessionResultComposer(plugin: plugin, agent: nil)
                }
                .background(Constants.lightBackground)
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(threads) { thread in
                                SessionResultThreadRow(thread: thread, isSelected: thread.id == selectedID)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selectedID = thread.id }
                            }
                        }
                        .padding(8)
                    }
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 360)
                    Rectangle().fill(Constants.line).frame(width: 1)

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
                        SessionResultComposer(plugin: plugin, agent: selectedThread?.agent)
                    }
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Constants.lightBackground)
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

    private func threadDetail(_ thread: SessionResultThread) -> some View {
        let latest = thread.latestEntry
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(thread.title ?? latest.label)
                        .font(Constants.heading(size: 15, weight: .semibold))
                        .foregroundColor(Constants.textPrimary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        AgentSourceBadge(source: thread.agent, compact: true)
                        Text(latest.project ?? "")
                            .font(Constants.body(size: 12))
                            .foregroundColor(Constants.textMuted)
                        Text(thread.sessionID)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Constants.textMuted.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
                if let session = sessionStore.sessions.first(where: { $0.id == thread.sessionID && $0.agentSource == thread.agent }) {
                    Button {
                        IDETerminalFocus.focusSession(session)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(ResultIconButtonStyle())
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
                    .buttonStyle(ResultIconButtonStyle())
                    .help(t("result_hook.copy_latest"))
                    .accessibilityLabel(t("result_hook.copy_latest"))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Rectangle().fill(Constants.line).frame(height: 1)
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
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Constants.textPrimary)
                            .frame(width: 32, height: 32)
                            .background(Constants.surfaceWhite, in: Circle())
                            .overlay(Circle().strokeBorder(Constants.border))
                            .shadow(color: Constants.cardHoverShadowColor, radius: Constants.cardHoverShadowRadius,
                                    y: Constants.cardHoverShadowY)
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

/// One session in the result list, styled like the rows on the Sessions page.
private struct SessionResultThreadRow: View {
    let thread: SessionResultThread
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let latest = thread.latestEntry
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AgentSourceBadge(source: thread.agent, compact: true)
                Text(latest.project ?? latest.label)
                    .font(Constants.body(size: 11))
                    .foregroundColor(Constants.textMuted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(thread.latest, format: .dateTime.month().day().hour().minute())
                    .font(Constants.body(size: 11))
                    .foregroundColor(Constants.textMuted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(thread.title ?? latest.label)
                    .font(Constants.heading(size: 13, weight: .semibold))
                    .foregroundColor(isSelected ? Constants.accentText : Constants.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if thread.entries.count > 1 {
                    Text("\(thread.entries.count)")
                        .font(Constants.body(size: 10, weight: .semibold))
                        .foregroundColor(Constants.textMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Constants.border, in: Capsule())
                        .help(String(format: t("result_hook.thread_count"), thread.entries.count))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall)
                .fill(isSelected ? Constants.orangePrimarySubtle
                      : (isHovered ? Constants.chip.opacity(0.6) : Constants.surfaceWhite))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall)
                .strokeBorder(isSelected ? Constants.orangePrimary.opacity(0.3) : Constants.border, lineWidth: 1)
        )
        .onHover { isHovered = $0 }
    }
}

/// Small square icon button used in the result header.
struct ResultIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Constants.textPrimary)
            .frame(width: 28, height: 28)
            .background(Constants.surfaceWhite, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Constants.border))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
