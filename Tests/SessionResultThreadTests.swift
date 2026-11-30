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

    /// Each result's span (time and body) is marked so the text view can draw it as a card.
    func testEachResultIsMarkedAsOneCard() {
        let rendered = ReportTextRenderer.renderThread([("20:39", "第一次"), ("20:53", "第二次\n\n- 列表")], palette: .init())
        let cards = ReportTextRenderer.cardRanges(in: rendered)
        XCTAssertEqual(cards.count, 2)
        let text = rendered.string as NSString
        XCTAssertTrue(text.substring(with: cards[0]).contains("20:39"))
        XCTAssertTrue(text.substring(with: cards[0]).contains("第一次"))
        XCTAssertFalse(text.substring(with: cards[0]).contains("20:53"))
        XCTAssertTrue(text.substring(with: cards[1]).hasPrefix("20:53"))
        XCTAssertTrue(text.substring(with: cards[1]).contains("列表"))
    }

    /// Cards hug their own text and keep a gap; the spacing between results is not inside a card.
    @MainActor
    func testCardsDoNotOverlap() throws {
        let scroll = ReportTextView.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let textView = try XCTUnwrap(scroll.documentView as? ReportTextView.CardTextView)
        textView.frame.size.width = 600
        textView.textStorage?.setAttributedString(ReportTextRenderer.renderThread(
            [("20:39", "第一次结果"), ("20:41", "第二次\n\n- 列表"), ("20:53", "第三次")], palette: .init()))
        textView.layoutManager?.ensureLayout(for: try XCTUnwrap(textView.textContainer))
        let cards = textView.cardRects()
        XCTAssertEqual(cards.count, 3)
        for (upper, lower) in zip(cards, cards.dropFirst()) {
            let gap = lower.minY - upper.maxY
            XCTAssertGreaterThan(gap, 4, "cards overlap or touch: \(cards)")
            XCTAssertLessThan(gap, ReportTextRenderer.cardGap, "spacing leaked into a card: \(cards)")
        }
        XCTAssertGreaterThan(cards[0].minY, 0)
        XCTAssertLessThanOrEqual(cards[0].maxX, textView.frame.width)
    }

    func testBottomIsReachedWithinTolerance() {
        XCTAssertTrue(ReportTextView.isAtBottom(visibleMaxY: 995, documentHeight: 1000))
        XCTAssertFalse(ReportTextView.isAtBottom(visibleMaxY: 900, documentHeight: 1000))
        XCTAssertTrue(ReportTextView.isAtBottom(visibleMaxY: 300, documentHeight: 200), "short text is always at bottom")
    }
}
