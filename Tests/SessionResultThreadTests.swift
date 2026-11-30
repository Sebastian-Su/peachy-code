import AppKit
import XCTest
@testable import PeachyPet

final class SessionResultThreadTests: XCTestCase {
    private func source(_ session: String, _ agent: AgentSource = .claudeCode, title: String?, minutes: Double) -> SessionResultSource {
        SessionResultSource(id: UUID(), sessionID: session, agent: agent, project: "p", sessionTitle: title,
                            receivedAt: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60))
    }

    /// Results of one session form one thread, oldest first; threads are ordered by their latest result.
    func testResultsOfOneSessionMergeIntoOneThread() throws {
        let a1 = source("A", title: "提测", minutes: 0)
        let b1 = source("B", .codex, title: "生图", minutes: 5)
        let a2 = source("A", title: "11 月 29 提测", minutes: 10)
        let sameIDOtherAgent = source("A", .codex, title: nil, minutes: 3)
        let threads = SessionResultThread.threads(from: [a2, b1, sameIDOtherAgent, a1])

        XCTAssertEqual(threads.map(\.sessionID), ["A", "B", "A"])
        XCTAssertEqual(threads[0].agent, .claudeCode)
        XCTAssertEqual(threads[0].entries.map(\.id), [a1.id, a2.id])
        XCTAssertEqual(threads[0].title, "11 月 29 提测", "the latest title names the thread")
        XCTAssertEqual(threads[0].latest, a2.receivedAt)
        XCTAssertEqual(threads[2].agent, .codex)
        XCTAssertNotEqual(threads[0].id, threads[2].id)
        XCTAssertEqual(SessionResultThread.thread(containing: a1.id, in: threads)?.id, threads[0].id)
        XCTAssertNil(SessionResultThread.thread(containing: UUID(), in: threads))
    }

    /// A thread is still one text, with each result led by its time.
    func testThreadRendersAsOneTextWithTimes() {
        let rendered = ReportTextRenderer.renderThread(
            [("20:39", "第一次 **结果**"), ("20:53", "- 第二次")],
            palette: .init()
        ).string
        let order = ["20:39", "第一次 结果", "20:53", "第二次"].map { rendered.range(of: $0)?.lowerBound }
        XCTAssertFalse(order.contains(nil), rendered)
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted())
        XCTAssertEqual(ReportTextRenderer.renderThread([("20:39", "只有一条")], palette: .init()).string.contains("只有一条"), true)
    }

    func testBottomIsReachedWithinTolerance() {
        XCTAssertTrue(ReportTextView.isAtBottom(visibleMaxY: 995, documentHeight: 1000))
        XCTAssertFalse(ReportTextView.isAtBottom(visibleMaxY: 900, documentHeight: 1000))
        XCTAssertTrue(ReportTextView.isAtBottom(visibleMaxY: 300, documentHeight: 200), "short text is always at bottom")
    }
}
