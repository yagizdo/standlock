/// The order for "a different image each break": every image once before any repeats, and
/// never the same image twice in a row when there are two or more.
public struct BreakImageShuffle: Sendable {
    private var remaining: [String] = []
    private var last: String?

    public init() {}

    /// - Parameter current: the image the next break would show now, so the first pick after
    ///   switching from a fixed image does not repeat it.
    public mutating func next(from images: [String], current: String? = nil) -> String? {
        if last == nil { last = current }
        remaining.removeAll { !images.contains($0) }
        if remaining.isEmpty {
            remaining = images.shuffled()
            if remaining.count > 1, remaining.first == last {
                remaining.swapAt(0, remaining.count - 1)
            }
        }
        guard !remaining.isEmpty else { return nil }
        last = remaining.removeFirst()
        return last
    }
}
