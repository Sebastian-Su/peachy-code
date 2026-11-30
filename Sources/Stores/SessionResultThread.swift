import Foundation

/// All saved results of one agent session, shown together in the result history.
struct SessionResultThread: Identifiable, Equatable {
    let agent: AgentSource
    let sessionID: String
    /// Oldest first, the order they are read in.
    let entries: [SessionResultSource]

    var id: String { "\(agent.rawValue):\(sessionID)" }
    var latestEntry: SessionResultSource { entries[entries.count - 1] }
    var latest: Date { latestEntry.receivedAt }
    /// The newest title the session had; titles can change as it goes on.
    var title: String? { entries.last(where: { $0.sessionTitle != nil })?.sessionTitle }

    /// Groups results by session; the session with the newest result comes first.
    static func threads(from sources: [SessionResultSource]) -> [SessionResultThread] {
        var order: [String] = []
        var groups: [String: [SessionResultSource]] = [:]
        for source in sources {
            let key = "\(source.agent.rawValue):\(source.sessionID)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(source)
        }
        return order.compactMap { key -> SessionResultThread? in
            guard let group = groups[key]?.sorted(by: { $0.receivedAt < $1.receivedAt }), let first = group.first else { return nil }
            return SessionResultThread(agent: first.agent, sessionID: first.sessionID, entries: group)
        }
        .sorted { $0.latest > $1.latest }
    }

    static func thread(containing reportID: UUID, in threads: [SessionResultThread]) -> SessionResultThread? {
        threads.first { $0.entries.contains { $0.id == reportID } }
    }
}
