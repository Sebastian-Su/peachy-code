import AppKit
import SwiftUI

/// One session's results as a single native text view: ⌘A, dragging and copying span every
/// result. It opens at the bottom, where the newest result is.
struct ReportTextView: NSViewRepresentable {
    struct Item: Equatable {
        let time: String
        let markdown: String
    }

    let items: [Item]
    /// Changing this scrolls to the bottom.
    var scrollToBottomRequest = 0
    var onBottomChange: (Bool) -> Void = { _ in }

    static func makeScrollView() -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.isRichText = true
            textView.textContainerInset = NSSize(width: 16, height: 16)
            textView.linkTextAttributes = [.cursor: NSCursor.pointingHand, .underlineStyle: NSUnderlineStyle.single.rawValue]
        }
        return scroll
    }

    /// Within a few points of the end counts as the bottom; a short text is always there.
    static func isAtBottom(visibleMaxY: CGFloat, documentHeight: CGFloat) -> Bool {
        visibleMaxY >= documentHeight - 8
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Self.makeScrollView()
        let coordinator = context.coordinator
        (scroll.documentView as? NSTextView)?.delegate = coordinator
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView?.postsFrameChangedNotifications = true
        coordinator.observers = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                   object: scroll.contentView, queue: .main) { [weak scroll] _ in
                MainActor.assumeIsolated { scroll.map(coordinator.reportBottom) }
            },
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                   object: scroll.documentView, queue: .main) { [weak scroll] _ in
                MainActor.assumeIsolated { scroll.map(coordinator.reportBottom) }
            },
        ]
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers = []
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onBottomChange = onBottomChange
        if coordinator.scrollRequest != scrollToBottomRequest {
            coordinator.scrollRequest = scrollToBottomRequest
            Self.scrollToBottom(scroll)
        }
        guard coordinator.items != items,
              let textView = scroll.documentView as? NSTextView else { return }
        coordinator.items = items
        let palette = ReportTextRenderer.Palette(
            text: NSColor(Constants.textPrimary),
            muted: NSColor(Constants.textMuted),
            link: NSColor(Constants.orangePrimary)
        )
        let items = items
        DispatchQueue.global(qos: .userInitiated).async {
            let rendered = ReportTextRenderer.renderThread(items.map { ($0.time, $0.markdown) }, palette: palette)
            DispatchQueue.main.async {
                // Another session may have been selected meanwhile.
                guard coordinator.items == items else { return }
                textView.textStorage?.setAttributedString(rendered)
                Self.scrollToBottom(scroll)
            }
        }
    }

    /// Layout settles over a run loop turn for long text, so scroll again once it has.
    private static func scrollToBottom(_ scroll: NSScrollView) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.scrollToEndOfDocument(nil)
        DispatchQueue.main.async { textView.scrollToEndOfDocument(nil) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var items: [Item]?
        var scrollRequest = 0
        var onBottomChange: (Bool) -> Void = { _ in }
        var observers: [NSObjectProtocol] = []
        private var atBottom: Bool?

        @MainActor func reportBottom(_ scroll: NSScrollView) {
            let bottom = ReportTextView.isAtBottom(visibleMaxY: scroll.contentView.bounds.maxY,
                                                   documentHeight: scroll.documentView?.frame.height ?? 0)
            guard bottom != atBottom else { return }
            atBottom = bottom
            onBottomChange(bottom)
        }

        /// Paths in reports (`/Users/…`) open in Finder or their app; other links open normally.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            if url.scheme == nil, url.path.hasPrefix("/") {
                let path = url.path.removingPercentEncoding ?? url.path
                return NSWorkspace.shared.open(URL(fileURLWithPath: path))
            }
            return NSWorkspace.shared.open(url)
        }
    }
}
