import Foundation

/// Edits to a Dock app list (bundle paths in display order).
public enum DockAppList {
    /// The paths without repeats, keeping the first of each (`open -n` lists an app twice).
    public static func unique(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        return paths.filter { seen.insert($0).inserted }
    }

    /// Swaps `path` with the entry `offset` places away; `fixed` (Finder) neither moves nor is passed.
    public static func moving(_ path: String, by offset: Int, in paths: [String], fixed: String) -> [String] {
        guard path != fixed, let index = paths.firstIndex(of: path),
              paths.indices.contains(index + offset), paths[index + offset] != fixed else { return paths }
        var result = paths
        result.swapAt(index, index + offset)
        return result
    }

    /// The strip and classic styles used to keep one global list, which the contexts take over.
    /// Contexts the user gave different apps keep theirs behind the pins, so neither is lost.
    /// Returns the contexts that changed.
    public static func adopting(_ pins: [String], into contexts: [DockContext]) -> [DockContext] {
        let shared = shareOneList(contexts)
        return changing(contexts) { shared ? pins : unique(pins + $0) }
    }

    /// An edit made on the Dock. It changes the active context, or with `everywhereIfShared` (for
    /// the styles that don't show which context is active) every context while they all hold the
    /// same apps. Returns the contexts that changed.
    public static func editing(
        _ contexts: [DockContext], active: UUID, everywhereIfShared: Bool, _ change: ([String]) -> [String]
    ) -> [DockContext] {
        let everywhere = everywhereIfShared && shareOneList(contexts)
        return changing(contexts.filter { everywhere || $0.id == active }, change)
    }

    private static func shareOneList(_ contexts: [DockContext]) -> Bool {
        Set(contexts.map(\.appPaths)).count == 1
    }

    private static func changing(_ contexts: [DockContext], _ change: ([String]) -> [String]) -> [DockContext] {
        contexts.compactMap { context in
            var changed = context
            changed.appPaths = change(context.appPaths)
            return changed.appPaths == context.appPaths ? nil : changed
        }
    }
}

/// Which window-server entries count as an app's windows.
public enum WindowFilter {
    public static func isAppWindow(layer: Int, alpha: Double, x: Double, width: Double, height: Double, isOnScreen: Bool) -> Bool {
        // Layer 0 is the normal window layer; tiny or transparent windows are helpers
        // (tooltips, shadows, invisible backing windows).
        guard layer == 0, alpha > 0, width >= 80, height >= 50 else { return false }
        // Many apps keep a hidden 500×500 placeholder at the left edge. Other off-screen windows
        // stay: they are minimized or on another Space.
        return isOnScreen || !(x == 0 && width == 500 && height == 500)
    }
}
