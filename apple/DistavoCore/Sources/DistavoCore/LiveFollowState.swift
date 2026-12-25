// LiveFollowState.swift — whether the Live Assist panel follows the newest line. Spec: docs/live-assist.md,
// "The panel".
//
//  - The panel starts following. It stops when THE READER moves the view up away from the bottom, and starts
//    again when the view is at the bottom. The view also moves up by itself (it grows when the behind line goes, a
//    cue card is dismissed or the panel is resized; text shrinks when a line is revised), so `LiveScrollTracker`
//    counts a move as the reader's only when the system says it was a user's scroll, or when neither the visible
//    height nor the text's height changed with it. Text growing below the view (new lines, before the panel has scrolled to them)
//    moves nothing, so it never stops following. (A bottom row's `onDisappear` in a lazy stack did not fire for a
//    reader who had scrolled up: seen on the running panel, 24 Dec 2026.)
//  - While it does not follow it counts the lines that became final since it stopped; the button says
//    "Latest" or "Latest (3 new)". Following again forgets the count.
//  - While it does not follow, the rows HOLD THEIR FIRST LINE: the panel shows the newest N lines, so without a
//    hold every new line would take one away above the reader and the text would slide out from under them. The
//    hold is the start time of the first row when following stopped (0 = every line was on screen). Following
//    again drops it.
//  - A JUMP to a search hit shows other rows than the newest ones, so it stays not following wherever it is
//    scrolled, until "Latest" is pressed (or the search is cleared).
// Pure.

public struct LiveFollowState: Equatable, Sendable {
    public private(set) var isFollowing = true
    /// The panel shows the rows around a search hit, not the newest ones.
    public private(set) var isJumped = false
    /// Final lines since following stopped.
    public private(set) var newLines = 0
    /// Where the rows begin while the reader is up; nil = the newest lines.
    public private(set) var heldFrom: Double?

    public init() {}

    public var buttonTitle: String? {
        guard !isFollowing else { return nil }
        return newLines > 0 ? "Latest (\(newLines) new)" : "Latest"
    }

    /// The view was scrolled or resized.
    public mutating func scrolled(atBottom: Bool, movedUp: Bool, lines: [LiveTranscriptLine] = [], newest: Int = 0) {
        guard !isJumped else { return }
        if atBottom {
            isFollowing = true
            newLines = 0
            heldFrom = nil
        } else if movedUp, isFollowing {
            isFollowing = false
            heldFrom = lines.count > newest && newest > 0 ? lines[lines.count - newest].start : 0
        }
    }

    /// The lines the panel shows when it is not jumped to a hit: the newest `newest`, or everything from the held
    /// first row. `lines` in log order (sorted by start).
    public func shown(_ lines: [LiveTranscriptLine], newest: Int) -> [LiveTranscriptLine] {
        guard let heldFrom else { return Array(lines.suffix(max(0, newest))) }
        return Array(lines.drop { $0.start < heldFrom })
    }

    public mutating func jumped() {
        isJumped = true
        isFollowing = false
        heldFrom = nil
    }

    public mutating func latest() {
        isJumped = false
        isFollowing = true
        newLines = 0
        heldFrom = nil
    }

    public mutating func finalLinesArrived(_ count: Int) {
        guard !isFollowing else { return }
        newLines += max(0, count)
    }
}

/// Where the scroll view stands, one look at a time, and whether the reader moved it up (see the header). `top` is
/// measured from the top of the text. Look only once the layout of a change has settled.
public struct LiveScrollTracker: Equatable, Sendable {
    public static let bottomSlack = 8.0
    private var last: (top: Double, visible: Double, document: Double)?

    public init() {}

    /// `userScrolled`: the system reported a user's own scroll since the last look.
    public mutating func observe(top: Double, visible: Double, document: Double,
                                 userScrolled: Bool) -> (atBottom: Bool, movedUp: Bool) {
        var movedUp = false
        if let last, top < last.top - 0.5 {
            movedUp = userScrolled || (abs(visible - last.visible) < 0.5 && abs(document - last.document) < 0.5)
        }
        last = (top, visible, document)
        return (top + visible >= document - Self.bottomSlack, movedUp)
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.last?.top == b.last?.top && a.last?.visible == b.last?.visible && a.last?.document == b.last?.document
    }
}
