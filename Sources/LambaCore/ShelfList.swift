import Foundation

/// The rules of the Dock shelf: which files stay, in which order.
public enum ShelfList {
    public static let limit = 20

    /// `items` with `new` appended: paths standardised, files already there left in place, and only the
    /// newest `limit` kept.
    public static func adding(_ new: [URL], to items: [URL], limit: Int = ShelfList.limit) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in items + new where url.isFileURL {
            let url = url.absoluteURL.standardizedFileURL
            if seen.insert(url.path).inserted { result.append(url) }
        }
        return Array(result.suffix(max(limit, 0)))
    }
}
