/// Something that was copied. Entries with the same `key` are the same thing copied again; entries
/// without one (images) are always new.
public protocol ClipboardEntry: Identifiable {
    associatedtype Key: Hashable
    var key: Key? { get }
}

/// The clipboard history: pinned entries first, then the recent ones, newest first. Pinned entries
/// don't count towards `limit` and survive `clear()`.
public struct ClipboardList<Entry: ClipboardEntry> {
    public let limit: Int
    public let pinLimit: Int
    public private(set) var pinned: [Entry] = []
    public private(set) var recent: [Entry] = []

    public init(limit: Int = 20, pinLimit: Int = 10) {
        self.limit = limit
        self.pinLimit = pinLimit
    }

    public var items: [Entry] { pinned + recent }
    public var canPin: Bool { pinned.count < pinLimit }

    public func isPinned(_ id: Entry.ID) -> Bool { pinned.contains { $0.id == id } }

    /// A new copy. The same thing as a pinned entry takes its place and stays pinned.
    public mutating func insert(_ entry: Entry) {
        if let key = entry.key {
            if let index = pinned.firstIndex(where: { $0.key == key }) {
                pinned[index] = entry
                return
            }
            recent.removeAll { $0.key == key }
        }
        recent.insert(entry, at: 0)
        trim()
    }

    /// An entry copied again from the history: a recent one moves to the top, a pinned one stays put.
    public mutating func moveToTop(_ id: Entry.ID, as refreshed: Entry) {
        if let index = pinned.firstIndex(where: { $0.id == id }) {
            pinned[index] = refreshed
        } else {
            recent.removeAll { $0.id == id }
            insert(refreshed)
        }
    }

    public mutating func pin(_ id: Entry.ID) {
        guard canPin, let index = recent.firstIndex(where: { $0.id == id }) else { return }
        pinned.append(recent.remove(at: index))
    }

    /// Back to the top of the recent entries, so unpinning never drops it at once.
    public mutating func unpin(_ id: Entry.ID) {
        guard let index = pinned.firstIndex(where: { $0.id == id }) else { return }
        recent.insert(pinned.remove(at: index), at: 0)
        trim()
    }

    public mutating func remove(_ id: Entry.ID) {
        pinned.removeAll { $0.id == id }
        recent.removeAll { $0.id == id }
    }

    /// What "Clear" does: pins stay.
    public mutating func clear() { recent.removeAll() }

    /// Forgets everything, pins included.
    public mutating func removeAll() {
        pinned.removeAll()
        recent.removeAll()
    }

    private mutating func trim() {
        if recent.count > limit { recent.removeLast(recent.count - limit) }
    }
}
