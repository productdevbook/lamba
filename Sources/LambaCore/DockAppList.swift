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

    /// The strip and classic styles used to keep one global list. Returns the contexts that should
    /// take it over: none if the user already gave contexts different apps.
    public static func adopting(_ pins: [String], into contexts: [DockContext]) -> [DockContext] {
        guard Set(contexts.map(\.appPaths)).count == 1 else { return [] }
        return contexts.filter { $0.appPaths != pins }.map { context in
            var context = context
            context.appPaths = pins
            return context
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
