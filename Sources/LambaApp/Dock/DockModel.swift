import AppKit
import Combine
import LambaCore

struct DockItem: Identifiable, Equatable {
    let path: String
    let name: String
    let icon: NSImage
    var isPinned: Bool
    var isRunning: Bool
    var isActive: Bool

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }

    static func == (lhs: DockItem, rhs: DockItem) -> Bool {
        lhs.path == rhs.path && lhs.isPinned == rhs.isPinned && lhs.isRunning == rhs.isRunning && lhs.isActive == rhs.isActive
    }
}

/// Pinned and running apps for the Lamba Dock, kept in sync with NSWorkspace. The pinned apps are
/// the active context's, in every Dock style.
final class DockModel: ObservableObject {
    @Published private(set) var pinned: [DockItem] = []
    @Published private(set) var others: [DockItem] = []

    private let contexts: ContextEngine
    /// The active context, as last published by `contexts`.
    private var context: DockContext?
    private var contextObserver: AnyCancellable?
    private var icons: [String: NSImage] = [:]
    private var names: [String: String] = [:]
    private var observers: [NSObjectProtocol] = []

    init(contexts: ContextEngine) {
        self.contexts = contexts
        adoptGlobalPins()
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        // Publishes the current value right away, which fills the Dock.
        contextObserver = contexts.$current.sink { [weak self] context in
            self?.context = context
            self?.refresh()
        }
    }

    deinit {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    func refresh() {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let runningPaths = Set(running.compactMap { $0.bundleURL?.path })
        let activePath = NSWorkspace.shared.frontmostApplication?.bundleURL?.path

        func item(_ path: String, pinned: Bool) -> DockItem {
            DockItem(
                path: path,
                name: name(for: path),
                icon: icon(for: path),
                isPinned: pinned,
                isRunning: runningPaths.contains(path),
                isActive: path == activePath
            )
        }

        let pinnedPaths = DockAppList.unique(context?.appPaths ?? [])
        let pinnedSet = Set(pinnedPaths)
        let otherPaths = context?.showOtherRunningApps == false ? [] : DockAppList.unique(running.compactMap(\.bundleURL?.path))
        let newPinned = pinnedPaths.map { item($0, pinned: true) }
        let newOthers = otherPaths.filter { !pinnedSet.contains($0) }.map { item($0, pinned: false) }
        if newPinned != pinned { pinned = newPinned }
        if newOthers != others { others = newOthers }
    }

    // MARK: Actions

    /// Launches the app, or brings it forward (reopening a window) if it is running.
    func open(_ item: DockItem) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: item.url, configuration: configuration)
    }

    func open(_ files: [URL], with item: DockItem) {
        NSWorkspace.shared.open(files, withApplicationAt: item.url, configuration: NSWorkspace.OpenConfiguration())
    }

    func hide(_ item: DockItem) {
        runningApps(item).forEach { $0.hide() }
    }

    func quit(_ item: DockItem) {
        runningApps(item).forEach { $0.terminate() }
    }

    func showInFinder(_ item: DockItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func pin(_ item: DockItem) {
        editApps { $0.contains(item.path) ? $0 : $0 + [item.path] }
    }

    func unpin(_ item: DockItem) {
        guard item.path != AppleDock.finderPath else { return }
        editApps { $0.filter { $0 != item.path } }
    }

    func move(_ item: DockItem, by offset: Int) {
        editApps { DockAppList.moving(item.path, by: offset, in: $0, fixed: AppleDock.finderPath) }
    }

    func reimportFromAppleDock() {
        editApps { _ in AppleDock.pinnedAppPaths() }
    }

    private func editApps(_ change: ([String]) -> [String]) {
        guard let active = contexts.current?.id else { return }
        // Only the islands style has a context chip to explain apps that differ by context.
        DockAppList.editing(contexts.contexts, active: active, everywhereIfShared: !isIslands, change)
            .forEach(contexts.update)
    }

    private var isIslands: Bool { Preferences.dockStyle == DockStyle.islands.rawValue }

    /// Edits made in the strip or classic style went to a global list; move them over once. The
    /// old list stays in the defaults.
    private func adoptGlobalPins() {
        guard !Preferences.dockPinsAdopted else { return }
        if let pins = Preferences.dockPinnedPaths, !isIslands {
            DockAppList.adopting(pins, into: contexts.contexts).forEach(contexts.update)
        }
        Preferences.dockPinsAdopted = true
    }

    static func moveToTrash(_ files: [URL]) {
        for file in files {
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }

    static func openTrash() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
    }

    /// Every instance of the app (`open -n` starts more than one).
    private func runningApps(_ item: DockItem) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == item.path }
    }

    private func name(for path: String) -> String {
        if let cached = names[path] { return cached }
        let name = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
        names[path] = name
        return name
    }

    private func icon(for path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}
