import Foundation

/// A time-based reveal of the actual, already received text. The display can shorten
/// the remaining duration when a task finishes, without jumping to the full value.
public struct RevealPlan: Sendable {
    public let from: Int
    public let to: Int
    public let start: TimeInterval
    public let duration: TimeInterval

    public init(from: Int, to: Int, start: TimeInterval, duration: TimeInterval? = nil) {
        self.from = from
        self.to = max(from, to)
        self.start = start
        self.duration = duration ?? min(2.0, max(0.48, Double(max(0, to - from)) / 850))
    }

    public func position(at time: TimeInterval) -> Int {
        let fraction = duration > 0 ? min(1, max(0, (time - start) / duration)) : 1
        return from + Int((Double(to - from) * fraction).rounded(.down))
    }

    /// Prevent splitting composite Unicode characters at a frame boundary.
    public static func safeBoundary(in text: NSString, at proposed: Int) -> Int {
        let index = max(0, min(proposed, text.length))
        guard index > 0, index < text.length else { return index }
        let range = text.rangeOfComposedCharacterSequence(at: index - 1)
        return NSMaxRange(range) > index ? range.location : index
    }

    public static func commonPrefix(_ old: NSString, _ new: NSString) -> Int {
        var index = 0
        let limit = min(old.length, new.length)
        while index < limit && old.character(at: index) == new.character(at: index) { index += 1 }
        return min(safeBoundary(in: old, at: index), safeBoundary(in: new, at: index))
    }
}
