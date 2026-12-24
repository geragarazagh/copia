// The big window (his word 2026-11-14: opening the app or ⌘, shows the whole history «как файлы», like Finder's views,
// keeping only what a clipboard needs). A sidebar by kind, then Recently Deleted and Settings; three views of the same
// items: Icons ⌘1, List ⌘2, Gallery ⌘4; Sort By; Show View Options ⌘J; one fixed toolbar as Finder's (Sidebar · title
// · View · Sort By · Share · Search) with no Customize Toolbar… and no Icon and Text / Text Only right-click (his word
// 2026-12-10, dev/rules.md section 3: the set is decided once, not by each user). The same store and the same verbs as the
// panel: ⌘C copies the selection in pick order in one write, ⌘⌫ moves it to Recently Deleted, ⌘Z brings it back, Space
// is Quick Look (Apple's own panel, which zooms out of the item's picture), a double click copies.
//
// Columns (⌘3) is left out on purpose: Finder's column view walks a tree of folders, and a history is a flat list in
// time; its one level of nesting (twelve files in one copy) is already a stack picture and opens in Quick Look. ⌘3
// stays unused so that ⌘4 is Gallery, as in Finder (the hands remember Finder's numbers).
//
// Everything the window remembers (view, sort, icon size, columns, toolbar, size) lives in the history's own settings
// table, never in ~/Library/Preferences: the app keeps one removable folder (dev/rules.md, section 3).
import AppKit
import Quartz
import UniformTypeIdentifiers

enum Pane: String, CaseIterable {
    case all, text, links, images, video, audio, files, colors, deleted, settings

    var title: String {
        switch self {
        case .all: L("All")
        case .text: L("Text")
        case .links: L("Links")
        case .images: L("Images")
        case .video: L("Video")
        case .audio: L("Audio")
        case .files: L("Files")
        case .colors: L("Colors")
        case .deleted: L("Recently Deleted")
        case .settings: L("Settings")
        }
    }

    var symbol: String {
        switch self {
        case .all: "doc.on.clipboard"
        case .text: "text.alignleft"
        case .links: "link"
        case .images: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .files: "folder"
        case .colors: "paintpalette"
        case .deleted: "trash"
        case .settings: "gearshape"
        }
    }
}

/// Which pane an entry shows in. Images, video and audio are what was copied as such, picture data or files of that
/// type alike (a screenshot copied in Finder is an image to the person); Files is everything copied as files.
func inPane(_ e: Entry, _ p: Pane) -> Bool {
    func files(_ t: UTType) -> Bool {
        guard e.kind == .files else { return false }
        let names = e.text.split(separator: "\n")
        return !names.isEmpty && names.allSatisfy { UTType(filenameExtension: ($0 as NSString).pathExtension)?.conforms(to: t) == true }
    }
    switch p {
    case .all, .deleted: return true
    case .text: return e.kind == .text || (e.kind == .other && e.hasText)
    case .links: return e.kind == .link
    case .images: return e.kind == .image || files(.image)
    case .video: return files(.movie)
    case .audio: return files(.audio)
    case .files: return e.kind == .files
    case .colors: return e.kind == .color
    case .settings: return false
    }
}

enum ViewMode: Int, CaseIterable {
    case icons = 1, list = 2, gallery = 4
    var title: String { switch self { case .icons: L("as Icons"); case .list: L("as List"); case .gallery: L("as Gallery") } }
    /// Finder's own symbols (its toolbar and View menu on macOS 27.2: the gallery is squares below a rectangle).
    var symbol: String { switch self { case .icons: "square.grid.2x2"; case .list: "list.bullet"; case .gallery: "squares.below.rectangle" } }
    /// The symbol beside the item in a menu, as Finder's View menu draws its views: from macOS 26 on; macOS 27 hides
    /// menu images unless the item asks for them (NSMenuItem.preferredImageVisibility, new in the 27 SDK), and Finder's
    /// view items ask, the rest of its items carry none (seen on 27.2, 2026-11-14). Before 26 Apple's menus have none.
    func dress(_ it: NSMenuItem) {
        guard #available(macOS 26.0, *) else { return }
        it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if #available(macOS 27.0, *) { it.preferredImageVisibility = .visible }
    }
}

enum SortKey: String, CaseIterable {
    case date, name, kind, size, app
    var title: String {
        switch self { case .date: L("Date Copied"); case .name: L("Name"); case .kind: L("Kind"); case .size: L("Size"); case .app: L("Application") }
    }
    /// Finder's first direction for each: newest and biggest first, words from A.
    var ascendingFirst: Bool { self == .name || self == .kind || self == .app }
}

/// The Kind column, as Finder names kinds: a single file by its type («Аудио MPEG-4»), the rest by what was copied.
func kindName(_ e: Entry) -> String {
    switch e.kind {
    case .image: return L("Image")
    case .files where e.count == 1:
        let ext = (e.text as NSString).pathExtension
        return UTType(filenameExtension: ext)?.localizedDescription ?? L("File")
    case .files: return L("Files")
    default: return kindLabel(e)
    }
}

func appName(_ id: String?) -> String {
    guard let id, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return "" }
    return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
}

// MARK: the controller

/// ⌘V, Edit › Paste and the right-click menu all come here.
final class SearchEditor: NSTextView {
    override func paste(_ sender: Any?) {
        guard NSPasteboard.general.string(forType: .string) != nil else { return }   // pasteText hands a copy with no text back to paste
        pasteText(into: self, limit: PanelController.queryLimit)
    }
}

final class BrowserController: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private lazy var searchEditor: SearchEditor = { let e = SearchEditor(); e.isFieldEditor = true; return e }()
    /// The app's one undo (panel.swift, appUndo): Edit > Undo here also takes back what the panel deleted.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { appUndo }

    let store: Store
    weak var monitor: Monitor?
    /// Re-registers the hot key after it is changed in Settings.
    var onHotKeyChange: (() -> Void)?
    /// The list keys changed in Settings (the panel reads them again).
    var onKeysChange: () -> Void = {}
    /// Settings' «Allow…» beside Paste into Apps.
    var allowPasting: () -> Void = {}
    /// Set by the app: copies made here join the paste queue as any copy does (true: as plain text).
    var copied: ([Int64], Bool) -> Void = { _, _ in }
    /// Set by the app: ⌘V into the app that was in front before this window (Paste in the item menu).
    var pasteInto: () -> Void = {}
    /// Settings' «Position on Screen» changed (the panel takes it).
    var onPlaceChange: ((Place, NSScreen) -> Void)?
    private(set) var window: BrowserWindow?
    private let split = NSSplitViewController()
    let sidebar = SidebarController()
    let content = ContentController()
    var toolbar: NSToolbar?
    var searchItem: NSSearchToolbarItem?
    var viewItem: NSToolbarItemGroup?
    private(set) var all: [Entry] = []
    private(set) var shown: [Entry] = []
    /// The selection in the order it was picked (the paste order), as the panel's badges show it.
    private(set) var order: [Int64] = []
    var query = ""
    /// The lines the search found, in texts and in pictures: as a list row shows them, and
    /// cut closer to the match for an icon's two short lines (picturetext.swift).
    var found = FoundLines(), foundShort = FoundLines(lead: foundLeadShort)
    var pasteboard = NSPasteboard.general
    private(set) var contentMin: CGFloat = IconsView.width(columns: 5, iconSize: 64)
    private(set) var minHeight: CGFloat = 52 + SettingsView.columnHeight
    private var perSidebar: CGFloat = 0
    private var remeasuring = false
    private lazy var sizer = BrowserSizer(owner: self)

    var pane: Pane { didSet { store.setSetting("browser.pane", pane.rawValue) } }
    var mode: ViewMode { didSet { store.setSetting("browser.mode", String(mode.rawValue)) } }
    var sort: SortKey { didSet { store.setSetting("browser.sort", sort.rawValue) } }
    var ascending: Bool { didSet { store.setSetting("browser.ascending", ascending ? "1" : "0") } }
    var iconSize: CGFloat { didSet { store.setSetting("browser.iconSize", String(Int(iconSize))) } }
    /// List view columns besides Name, in order.
    var columns: [SortKey] { didSet { store.setSetting("browser.columns", columns.map(\.rawValue).joined(separator: ",")) } }

    init(store: Store, monitor: Monitor?) {
        self.store = store
        self.monitor = monitor
        pane = store.setting("browser.pane").flatMap(Pane.init) ?? .all
        mode = store.setting("browser.mode").flatMap(Int.init).flatMap(ViewMode.init) ?? .icons
        let s = store.setting("browser.sort").flatMap(SortKey.init) ?? .date
        sort = s
        ascending = store.setting("browser.ascending").map { $0 == "1" } ?? s.ascendingFirst
        iconSize = store.setting("browser.iconSize").flatMap(Double.init).map { CGFloat($0) } ?? 64
        columns = store.setting("browser.columns").map { $0.split(separator: ",").compactMap { SortKey(rawValue: String($0)) } }
            ?? [.date, .size, .kind, .app]
        super.init()
        sidebar.owner = self
        content.owner = self
        // Quick Look's pictures of files arrive one by one: the visible items are drawn again, at most every 0.2 s.
        NotificationCenter.default.addObserver(forName: Thumbs.ready, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.thumbRedraw else { return }
            self.thumbRedraw = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.thumbRedraw = false
                guard self.isVisible else { return }
                if self.content.items?.redrawPictures() == true { self.content.items?.select(Set(self.order)) }
            }
        }
    }
    private var thumbRedraw = false

    var isVisible: Bool { window?.isVisible == true }

    /// Opens the window (made on first use) at `pane`, or at the pane last used.
    func show(_ p: Pane? = nil) {
        let w = window ?? makeWindow()
        if let p { pane = p }
        reload()
        sidebar.select(pane)
        if let s = trialScreen(), !w.isVisible {
            w.setFrame(NSRect(x: s.visibleFrame.midX - w.frame.width / 2, y: s.visibleFrame.midY - w.frame.height / 2,
                              width: w.frame.width, height: w.frame.height), display: false)
        }
        // A trial on a display of its own inside his session never takes his keyboard; a trial in the agents' own
        // login session (cs) is a whole Mac of its own and runs as he would.
        if trial && trialDisplay != nil { w.orderFrontRegardless(); return }
        // Dock: while this window is open the app is a normal one, with its icon lit in the Dock and its menu bar,
        // as his apps with a window are (his word 2026-11-14 ~13:35); the panel alone never puts anything there.
        // The policy goes first, so the window comes up already in a regular app and the menu bar with it.
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        // The window opens only on the person's own word (⌘, in the panel, the app opened again), so it takes the
        // front. The cooperative activate() of macOS 14+ was refused when the ⌘, came from the panel, a window of an
        // app not yet active (macOS 27.2, cs, 2026-11-14: the window opened behind Finder and Finder's menu bar
        // stayed; tried before this call too, it still lost); this older call brings it forward there.
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Back to no Dock icon and no menu bar once the window is gone. After the close has run, so the window is
    /// already off screen when the icon leaves and the next app takes the front in the same step.
    private func leaveDock() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isVisible, NSApp.activationPolicy() != .accessory else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func makeWindow() -> BrowserWindow {
        let screen = trialScreen() ?? NSScreen.main
        let v = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let (defaultSize, minSize) = Self.windowSizing(visibleFrame: v, measuredContentMin: Self.toolbarMinimum, barHeight: 52)
        let w = BrowserWindow(contentRect: NSRect(origin: .zero, size: defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        w.owner = self
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.tabbingMode = .disallowed
        w.minSize = minSize
        w.contentMinSize = minSize
        w.titlebarSeparatorStyle = .automatic
        w.toolbarStyle = .unified
        let sideItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sideItem.minimumThickness = Self.sidebarMin
        sideItem.maximumThickness = Self.sidebarMax
        sideItem.canCollapse = true
        sideItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        let mainItem = NSSplitViewItem(viewController: content)
        mainItem.minimumThickness = max(200, contentMin - split.splitView.dividerThickness)
        mainItem.titlebarSeparatorStyle = .automatic
        split.addSplitViewItem(sideItem)
        split.addSplitViewItem(mainItem)
        split.splitView.dividerStyle = .thin
        w.contentViewController = split
        let tb = NSToolbar(identifier: "browser")
        tb.delegate = self
        // Fixed set: no Customize Toolbar…, no display-mode right-click (macOS 15+ splits the two switches; before 15
        // display modes follow allowsUserCustomization). Nothing saved is read back, so the items of the old
        // customisable bar (Delete, Quick Look; the stored «browser.toolbar» of 0.7 and earlier) cannot return.
        tb.allowsUserCustomization = false
        if #available(macOS 15.0, *) { tb.allowsDisplayModeCustomization = false }
        tb.autosavesConfiguration = false
        tb.displayMode = .iconOnly
        store.removeSetting("browser.toolbar")
        w.toolbar = tb
        toolbar = tb
        window = w
        applyMinimum()
        let activeScreen = screen ?? w.screen ?? NSScreen.main
        let vis = activeScreen?.visibleFrame ?? v
        let (defSize, curMin) = Self.windowSizing(visibleFrame: vis, measuredContentMin: contentMin, barHeight: max(38, w.frame.height - w.contentLayoutRect.height))
        if let f = store.setting("browser.frame") {
            let r = NSRectFromString(f)
            if r.width > 0 && r.height > 0 {
                w.setFrame(r, display: false)
                fitOnScreen()
            } else {
                w.setFrame(Self.firstFrame(visibleFrame: vis, defaultSize: defSize, minimum: curMin), display: false)
            }
        } else {
            w.setFrame(Self.firstFrame(visibleFrame: vis, defaultSize: defSize, minimum: curMin), display: false)
        }
        // Wide enough for the longest row («Recently Deleted»).
        let savedSide = CGFloat(store.setting("browser.sidebar").flatMap(Double.init) ?? Double(Self.sidebarWidth))
        split.splitView.setPosition(min(max(savedSide, Self.sidebarMin), sideItem.maximumThickness), ofDividerAt: 0)
        if store.setting("browser.sidebarHidden") == "1" { sideItem.isCollapsed = true }
        fitSidebar()
        return w
    }

    static let sidebarMin: CGFloat = 200
    static let sidebarWidth: CGFloat = 230
    static let sidebarMax: CGFloat = 320
    /// Fallback toolbar content minimum before BrowserSizer measures the real toolbar.
    static let toolbarMinimum: CGFloat = 470

    /// The window's first size and its smallest, derived from content, measured toolbar needs, and the screen's visible
    /// frame (dev/rules.md, section 3: works for every screen — 13" Air, 14", 16", 1024×768 — never hardcoded to one Mac).
    static func windowSizing(visibleFrame v: NSRect, measuredContentMin: CGFloat, barHeight: CGFloat) -> (defaultSize: NSSize, minSize: NSSize) {
        let baseGrid = IconsView.width(columns: 5, iconSize: 64)
        let rowH = IconItem.size(side: 64).height, lines: CGFloat = 12
        let chrome = barHeight + ContentController.statusH + 34 + 8 + 16   // toolbar, status bar, day title, insets
        let idealContentMin = max(baseGrid, measuredContentMin)
        let maxContentForScreen = max(200, (v.width - sidebarMin).rounded(.down))
        let clampedContentMin = max(200, min(idealContentMin, maxContentForScreen))
        let minW = min(v.width.rounded(.down), sidebarMin + clampedContentMin)
        let idealMinH = max(chrome + 2 * rowH + lines, barHeight + SettingsView.columnHeight)
        let minH = max(240, min(idealMinH, v.height.rounded(.down)))
        let idealDefW = sidebarWidth + 1 + baseGrid
        let idealDefH = max(chrome + 3 * rowH + 2 * lines, idealMinH)
        let margin: CGFloat = 8
        let defW = max(minW, min(idealDefW, max(minW, (v.width - 2 * margin).rounded(.down))))
        let defH = max(minH, min(idealDefH, max(minH, (v.height - 2 * margin).rounded(.down))))
        return (NSSize(width: defW, height: defH), NSSize(width: minW, height: minH))
    }

    /// First-open frame: default size clamped to visibleFrame less an 8 pt margin, never below minimum, centred
    /// horizontally and a third of the way down (as NSWindow.center() and Merum's firstFrame).
    static func firstFrame(visibleFrame v: NSRect, defaultSize: NSSize, minimum: NSSize) -> NSRect {
        let margin: CGFloat = 8
        let w = max(minimum.width, min(defaultSize.width, max(minimum.width, v.width - 2 * margin)))
        let h = max(minimum.height, min(defaultSize.height, max(minimum.height, v.height - 2 * margin)))
        let x = (v.midX - w / 2).rounded()
        let y = (v.minY + (v.height - h) * 2 / 3).rounded()
        let cx = min(max(x, v.minX), max(v.maxX - w, v.minX))
        let cy = min(max(y, v.minY), max(v.maxY - h, v.minY))
        return NSRect(x: cx, y: cy, width: w, height: h)
    }

    /// Maximum sidebar width that still leaves room for `contentMin` (and `perSidebar` toolbar allowance).
    static func maxSidebarWidth(windowWidth: CGFloat, contentMin: CGFloat, perSidebar: CGFloat) -> CGFloat {
        func fits(_ side: CGFloat) -> Bool { side + contentMin + (perSidebar * (side - sidebarMin)).rounded(.up) <= windowWidth }
        var most = min(sidebarMax, ((windowWidth - contentMin + perSidebar * sidebarMin) / (1 + perSidebar)).rounded(.down))
        while most > sidebarMin && !fits(most) { most -= 1 }
        return max(sidebarMin, most)
    }

    /// Measures the real toolbar off-screen and applies the resulting minimum clamped to the current screen.
    func applyMinimum() {
        guard let w = window else { return }
        defer { fitSidebar() }
        let need = sizer.measure()
        let v = (w.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let (_, minSize) = Self.windowSizing(visibleFrame: v, measuredContentMin: need.content, barHeight: need.barHeight)
        contentMin = max(200, minSize.width - Self.sidebarMin)
        perSidebar = need.perSidebar
        minHeight = minSize.height
        split.splitViewItems.last?.minimumThickness = max(200, contentMin - split.splitView.dividerThickness)
        w.minSize = minSize
        w.contentMinSize = minSize
        if w.frame.width < minSize.width - 0.5 || w.frame.height < minSize.height - 0.5 { fitOnScreen() }
    }

    /// Keeps the sidebar's maximum thickness within what fits beside `contentMin` without ever changing the window frame.
    func fitSidebar() {
        guard let w = window, let side = split.splitViewItems.first else { return }
        let most = Self.maxSidebarWidth(windowWidth: w.contentLayoutRect.width, contentMin: contentMin, perSidebar: perSidebar)
        if side.maximumThickness != most { side.maximumThickness = most }
    }

    /// Brings an off-screen or undersized frame onto its screen without disturbing tiled halves or valid placements.
    func fitOnScreen() {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        if screen.frame.contains(w.frame) && w.frame.width >= w.minSize.width - 0.5 && w.frame.height >= w.minSize.height - 0.5 { return }
        let v = screen.visibleFrame
        var f = w.frame
        f.size.width = min(max(f.width, w.minSize.width), max(v.width, w.minSize.width))
        f.size.height = min(max(f.height, w.minSize.height), max(v.height, w.minSize.height))
        f.origin.x = min(max(f.minX, v.minX), max(v.maxX - f.width, v.minX))
        f.origin.y = min(max(f.minY, v.minY), max(v.maxY - f.height, v.minY))
        if f != w.frame { w.setFrame(f, display: w.isVisible) }
    }

    /// The window's size and sidebar, into the store (nothing in ~/Library/Preferences).
    func saveLayout() {
        guard let w = window else { return }
        store.setSetting("browser.frame", NSStringFromRect(w.frame))
        if let side = split.splitViewItems.first {
            store.setSetting("browser.sidebarHidden", side.isCollapsed ? "1" : "0")
            if !side.isCollapsed { store.setSetting("browser.sidebar", String(Double(side.viewController.view.frame.width))) }
        }
    }

    func windowWillClose(_ n: Notification) {
        saveLayout()
        leaveDock()
        QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared().orderOut(nil) : ()
    }
    func windowDidDeminiaturize(_ n: Notification) { reload() }   // in the Dock it was not told of what was copied and deleted
    func windowDidResize(_ n: Notification) { fitSidebar(); content.relayout() }
    func windowDidChangeScreen(_ n: Notification) { applyMinimum() }

    private func settleBarSoon() {
        guard !remeasuring else { return }
        remeasuring = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.remeasuring = false
            self.applyMinimum()
            self.relayoutBar()
        }
    }

    private func relayoutBar() {
        guard let w = window, let frame = w.contentView?.superview else { return }
        func mark(_ v: NSView) { v.needsLayout = true; v.subviews.forEach(mark) }
        for v in frame.subviews where v !== w.contentView { mark(v) }
        frame.layoutSubtreeIfNeeded()
    }

    // MARK: data

    /// Reads the store again and shows the pane's entries, searched and sorted; the selection keeps what is still there.
    func reload() {
        all = store.entries(deleted: pane == .deleted)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = all.filter { inPane($0, pane) }
        let (read, hit, byPicture) = store.find(q, among: Set(list.map(\.id)), readings: readingsOnOtherLayouts)
        found.reset(read, ids: byPicture)
        foundShort.reset(read, ids: byPicture)
        if !q.isEmpty { list = list.filter { hit.contains($0.id) } }
        shown = sorted(list)
        let ids = Set(shown.map(\.id))
        order.removeAll { !ids.contains($0) }
        updateTitle()
        content.show(pane: pane, mode: mode)
        content.items?.reload()
        content.items?.select(Set(order))
        updateStatus()
        validateToolbar()
    }

    func sorted(_ l: [Entry]) -> [Entry] {
        // Each app's name once: asked for inside the comparison it was looked up a hundred thousand times for 3 000 entries.
        let names = sort == .app ? Dictionary(uniqueKeysWithValues: Set(l.map(\.app)).map { ($0, appName($0)) }) : [:]
        func cmp(_ a: Entry, _ b: Entry) -> ComparisonResult {
            switch sort {
            case .date: return a.copied == b.copied ? .orderedSame : (a.copied < b.copied ? .orderedAscending : .orderedDescending)
            case .name: return shownTitle(a).localizedStandardCompare(shownTitle(b))
            case .kind: return kindName(a).localizedStandardCompare(kindName(b))
            case .size: return a.bytes == b.bytes ? .orderedSame : (a.bytes < b.bytes ? .orderedAscending : .orderedDescending)
            case .app: return (names[a.app] ?? "").localizedStandardCompare(names[b.app] ?? "")
            }
        }
        return l.sorted { a, b in
            let c = cmp(a, b)
            if c == .orderedSame { return a.copied > b.copied }   // ties: newest first, as the history
            return ascending ? c == .orderedAscending : c == .orderedDescending
        }
    }

    func entry(_ id: Int64) -> Entry? { all.first { $0.id == id } }
    var picked: [Entry] {   // one pass: entry(_:) per id is quadratic under ⌘A
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { byId[$0] }
    }

    private func updateTitle() {
        guard let w = window else { return }
        w.title = pane == .all ? L("Clipboard") : pane.title
        // No subtitle: the status bar already counts (0.4 said «21 objects» twice; Finder's title stands alone).
        w.subtitle = ""
    }

    /// «Выбрано 4 из 14 · 3 381 символ · 519 слов · ≈ 2 737 токенов · 6,2 МБ», or the count alone.
    func updateStatus() {
        let s = NSMutableAttributedString()
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        if order.isEmpty {
            s.append(NSAttributedString(string: counted(shown.count, "object|objects"), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
        } else {
            let picked = self.picked
            let f = Facts(picked)
            if !f.complete { TextStats.shared.prepare(picked, store: store) { [weak self] in self?.updateStatus() } }
            s.append(NSAttributedString(string: String(format: L("%@ of %@ selected"), grouped(order.count), grouped(shown.count)),
                                        attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            if !f.parts.isEmpty {
                s.append(NSAttributedString(string: "  ·  " + f.parts.joined(separator: "  ·  "), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        if store.damaged { s.append(NSAttributedString(string: "  ·  " + Store.damageNote, attributes: [.font: font, .foregroundColor: NSColor.systemRed])) }
        content.setStatus(s)
    }

    // MARK: selection (from the views)

    /// The view's selection changed: the order keeps what stays picked, new picks go to its end in the direction they
    /// were made; picking everything at once (⌘A) is the order of copying, oldest first, as in the panel.
    func selectionChanged(to ids: Set<Int64>, cursor: Int64? = nil) {
        let before = order
        var o = order.filter { ids.contains($0) }
        let had = Set(o)
        let added = shown.map(\.id).filter { ids.contains($0) && !had.contains($0) }
        if ids.count == shown.count && shown.count > 1 && added.count > 1 && before.count < shown.count - 1 {
            // ⌘A: the picks keep their numbers, the rest follow in the order of copying (as Selection.all).
            o += shown.sorted { $0.copied < $1.copied }.map(\.id).filter { !had.contains($0) }
        } else if let c = cursor, added.contains(c), added.count > 1, let ci = shown.firstIndex(where: { $0.id == c }),
                  let first = shown.firstIndex(where: { $0.id == added.first }), ci < first {
            o += added.reversed()   // a range stretched upwards: picked from the anchor up
        } else {
            o += added
        }
        order = o
        content.items?.updateBadges()
        updateStatus()
        validateToolbar()
        if QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible {
            window?.refreshPreviewItems()
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: actions

    @objc func copy(_ sender: Any?) {
        guard pane != .deleted, !order.isEmpty else { return }
        guard !Copia.gone(picked, store: store) else { flashStatus(L("The file is not there any more")); return }
        let r = Copia.write(picked.map { ($0, store.reps($0.id)) }, store: store, to: pasteboard)
        monitor?.ownCount = r.count
        copied(order, false)
        used()
    }

    /// The item menu's Paste: the picks in one write, then ⌘V into the app that was in front before this window (it
    /// comes forward; this window stays). As the panel's, it goes past an open paste queue.
    /// Not named paste(_:): that is Edit > Paste (⌘V), which reached this window and pasted into another app.
    @objc func pasteIntoApp(_ sender: Any?) {
        guard pane != .deleted, !order.isEmpty else { return }
        guard !Copia.gone(picked, store: store) else { flashStatus(L("The file is not there any more")); return }
        let own = Copia.write(picked.map { ($0, store.reps($0.id)) }, store: store, to: pasteboard).count; monitor?.ownCount = own
        lastPasted = (order, false)
        used()
        pasteInto()
    }
    /// The picks of the last Paste made here (App.lastPaste).
    private(set) var lastPasted: ([Int64], Bool)?

    @objc func pastePlainIntoApp(_ sender: Any?) {
        let t = Copia.plainText(picked, store: store)
        guard pane != .deleted, !t.isEmpty else { return }
        let own = Copia.writePlain(t, concealed: picked.contains(where: \.concealed), to: pasteboard); monitor?.ownCount = own
        lastPasted = (order, true)
        used()
        pasteInto()
    }

    /// The queue's key with items picked in this window, when it is the one in front (the panel's picksForQueue). The
    /// window stays with nothing picked, so the key pressed again closes the queue and never adds the same items twice.
    func picksForQueue() -> [Int64]? {
        guard window?.isKeyWindow == true, pane != .deleted, pane != .settings, !order.isEmpty else { return nil }
        let ids = order
        used()
        order = []
        content.items?.select([])
        selectionChanged(to: [])
        flashStatus(String(format: L("Added to Paste Queue: %@"), counted(ids.count, "object|objects")))
        return ids
    }

    @objc func showInFinderFromMenu(_ sender: Any?) { showInFinder(picked, store: store) }
    @objc func showInBrowserFromMenu(_ sender: Any?) { showInBrowser(picked, store: store) }
    /// ⌘R, as in the panel (menu.swift, showOrigin).
    func showOrigin() {
        let picked = self.picked
        guard !picked.isEmpty else { return }
        if picked.allSatisfy({ $0.page != nil }) { showInBrowserFromMenu(nil) }
        else if picked.allSatisfy({ $0.kind == .link }) { openInBrowser(picked) }
        else if !showInFinder(picked, store: store), picked.contains(where: { $0.kind == .files }) { flashStatus(L("The file is not there any more")) }
    }
    @objc func openInBrowserFromMenu(_ sender: Any?) { openInBrowser(picked) }

    /// The list keys of Settings in this window (keys.swift): the same verbs on the selection, but nothing is pasted and
    /// the window stays, so Paste's key (Return) copies and Paste as Plain Text's copies plain text (his answer
    /// 2026-11-15 ~15:35: «Return copies, the same logic as the panel»). ⌫ deletes as ⌘⌫; Esc clears the search, then the
    /// selection. Letters do nothing (his no to type-to-search).
    func itemsKey(_ e: NSEvent) -> Bool {
        if e.keyCode == 53 && e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if !query.isEmpty {
                query = ""
                searchItem?.searchField.stringValue = ""
                reload()
                content.items?.scrollToSelection()   // what was found and picked, among its neighbours, as in the panel
            } else if !order.isEmpty {
                order = []
                content.items?.select([])
                selectionChanged(to: [])
            }
            return true
        }
        guard pane != .settings, let a = store.keys.action(e) else { return false }
        switch a {
        case .paste, .copy:
            guard pane != .deleted, !order.isEmpty else { return false }
            if Copia.gone(picked, store: store) { copy(nil); return true }   // it says so
            copy(nil)
            flashStatus(String(format: L("Copied: %@"), counted(order.count, "object|objects")))
        case .pastePlain:
            guard pane != .deleted, !order.isEmpty else { return false }
            // Said only when something was copied: a picture may hold no text.
            guard Copia.hasPlainText(picked, store: store) else { flashStatus(noTextNote(picked, store: store)); return true }
            copyAsPlainText(nil)
            flashStatus(String(format: L("Copied as plain text: %@"), counted(order.count, "object|objects")))
        case .delete: moveToRecentlyDeleted(nil)
        case .preview: quickLook(nil)
        case .pick: return false   // ⌘1, ⌘2, ⌘4 are Finder's views here
        }
        return true
    }

    /// Copied back: the picked entries move to the top (Store.touch), here and in the panel; the selection stays and
    /// stays in sight.
    func used() {
        store.touch(order)
        reload()
        content.items?.scrollToSelection()
        panelReload()
    }

    @objc func copyAsPlainText(_ sender: Any?) {
        let t = Copia.plainText(picked, store: store)
        guard !t.isEmpty else { return }
        let own = Copia.writePlain(t, concealed: picked.contains(where: \.concealed), to: pasteboard); monitor?.ownCount = own
        copied(order, true)
        used()
    }

    /// ⌘⌫: no question, into Recently Deleted; ⌘Z (Edit > Undo) brings the same items back. In Recently Deleted
    /// itself it is Finder's «Delete Immediately…», which asks, since nothing brings that back.
    @objc func moveToRecentlyDeleted(_ sender: Any?) {
        // ⌘⌫ with the caret in the search deletes there, as in every text field: the menu took the key and the picked items went.
        if sender is NSMenuItem, NSApp.currentEvent?.type == .keyDown, let ed = window?.firstResponder as? SearchEditor { ed.deleteToBeginningOfLine(nil); return }
        let ids = order
        guard !ids.isEmpty else { return }
        if pane == .deleted { deleteImmediately(sender); return }
        let next = nextAfter(ids)
        guard store.delete(ids) else { flashStatus(L("Nothing was deleted: the history could not be written")); return }
        order = []   // a second ⌘⌫ while they fade had the same ones again, and left an empty step for ⌘Z
        undoStep(ids, L("Delete"), deleted: true)
        // The deleted items fade (150 ms, the system's ease), then the rest close up in one frame; the status bar says
        // where they went (his review of 0.4: deleting was silent).
        let views = ids.compactMap { content.items?.anchorView(for: $0) }.filter { !($0 === content.items?.anchorView(for: nil)) }
        let finish = { [weak self] in
            guard let self else { return }
            for v in views { v.alphaValue = 1 }
            if self.order.isEmpty { self.order = next.map { [$0] } ?? [] }   // else picked by a click meanwhile
            self.reload()
            self.panelReload()
            self.flashStatus(String(format: L("Moved to Recently Deleted: %@"), counted(ids.count, "object|objects")) + "  ·  ⌘Z")
        }
        if views.isEmpty || mode == .gallery || Ticker.manual { finish(); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.15
            for v in views { v.animator().alphaValue = 0 }
        }, completionHandler: finish)
    }

    /// A note in the status bar for a few seconds, then the counts again.
    func flashStatus(_ text: String) {
        statusNote = text
        content.setStatus(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor.secondaryLabelColor]))
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.statusNote == text else { return }
            self.statusNote = nil
            self.updateStatus()
        }
    }
    private var statusNote: String?

    /// One step of Edit > Undo between the history and Recently Deleted (`deleted`: they were just deleted), there and back as
    /// often as asked: Put Back is taken back too, and a redone Delete can be undone again.
    private func undoStep(_ ids: [Int64], _ name: String, deleted: Bool) {
        appUndo.registerUndo(withTarget: self) { c in
            guard deleted ? c.store.undelete(ids) : c.store.delete(ids) else {
                c.flashStatus(L("Nothing was changed: the history could not be written"))
                DispatchQueue.main.async { c.undoStep(ids, name, deleted: deleted) }   // this step is used up: another for the next try
                return
            }
            c.undoStep(ids, name, deleted: !deleted)
            // HIG, Undo: show what came back, in the list it came back to.
            if deleted == (c.pane != .deleted) { c.order = ids } else { c.order.removeAll { ids.contains($0) } }
            c.reload()
            c.content.items?.scrollToSelection()
            c.panelReload()
        }
        appUndo.setActionName(name)
    }

    /// The row that takes the first deleted row's place, as the panel and Finder pick it.
    private func nextAfter(_ ids: [Int64]) -> Int64? {
        let list = shown.map(\.id)
        guard let first = list.firstIndex(where: { ids.contains($0) }) else { return nil }
        let left = list.filter { !ids.contains($0) }
        return left.isEmpty ? nil : left[min(first, left.count - 1)]
    }

    /// Recently Deleted: back into the history.
    @objc func putBack(_ sender: Any?) {
        let ids = order
        guard pane == .deleted, !ids.isEmpty else { return }
        guard store.undelete(ids) else { flashStatus(L("Nothing was put back: the history could not be written")); return }
        undoStep(ids, L("Put Back"), deleted: false)
        order = []
        reload()
        panelReload()
    }

    @objc func deleteImmediately(_ sender: Any?) {
        let ids = order
        guard pane == .deleted, !ids.isEmpty, let w = window else { return }
        let a = NSAlert()
        a.messageText = ids.count == 1 ? L("Delete this item immediately?") : String(format: L("Delete %@ immediately?"), counted(ids.count, "object|objects"))
        a.informativeText = L("You can’t undo this action.")
        a.addButton(withTitle: L("Delete")).hasDestructiveAction = true
        a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            guard self.store.erase(ids) else { self.flashStatus(L("Nothing was deleted: the history could not be written")); return }
            self.store.cleanFiles()
            self.order = []
            self.reload()
        }
    }

    /// Settings' «Clear Clipboard History…»: everything into Recently Deleted, after one question (the «…» promises
    /// it), and ⌘Z brings it all back.
    func clearHistory() {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = L("Clear clipboard history?")
        a.informativeText = L("Everything copied moves to Recently Deleted.")
        a.addButton(withTitle: L("Clear"))
        a.addButton(withTitle: L("Cancel"))
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            let ids = self.store.entries().map(\.id)
            guard self.store.delete(ids) else { self.flashStatus(L("Nothing was deleted: the history could not be written")); return }
            self.undoStep(ids, L("Clear"), deleted: true)
            self.reload()
            self.panelReload()
        }
    }

    /// Settings or history changed from outside (copia-cli): Settings shows them again.
    func settingsChanged() { content.refreshSettings() }

    /// The panel shows the same store: it reads it again after a change made here.
    var panelReload: () -> Void = {}

    @objc func selectAll(_ sender: Any?) {
        guard pane != .settings else { return }
        content.items?.select(Set(shown.map(\.id)))
        selectionChanged(to: Set(shown.map(\.id)))
    }

    @objc func showIcons(_ sender: Any?) { setMode(.icons) }
    @objc func showList(_ sender: Any?) { setMode(.list) }
    @objc func showGallery(_ sender: Any?) { setMode(.gallery) }
    @objc func viewSwitched(_ g: NSToolbarItemGroup) { setMode(ViewMode.allCases[max(0, g.selectedIndex)]) }

    /// A view change lands in one frame, as Finder's: the new view is there with the same selection.
    func setMode(_ m: ViewMode) {
        mode = m
        if pane == .settings { pane = .all; sidebar.select(.all) }
        reload()
        if let i = ViewMode.allCases.firstIndex(of: m) { viewItem?.selectedIndex = i }
        content.items?.scrollToSelection()
    }

    @objc func sortBy(_ it: NSMenuItem) {
        guard let k = (it.representedObject as? String).flatMap(SortKey.init) else { return }
        setSort(k, ascending: k == sort ? ascending : k.ascendingFirst)
    }

    func setSort(_ k: SortKey, ascending a: Bool) {
        sort = k; ascending = a
        reload()
        content.items?.scrollToSelection()
        ViewOptions.shared.refresh()
    }

    @objc func showViewOptions(_ sender: Any?) { ViewOptions.shared.toggle(for: self) }

    @objc func quickLook(_ sender: Any?) {
        let p = QLPreviewPanel.shared()!
        if p.isVisible { p.orderOut(nil) } else { p.makeKeyAndOrderFront(nil) }
    }

    @objc func search(_ f: NSSearchField) {
        let had = !query.isEmpty
        query = f.stringValue
        reload()
        if had && query.isEmpty { content.items?.scrollToSelection() }   // cleared (its x, or Esc in it): the pick stays in sight
    }

    /// ⌘F: into the search field (a selector of its own: NSCollectionView answers Find itself and swallowed it).
    /// The search's editor takes a paste as the panel's does (pasteText, panel.swift): AppKit's own let a copied text with
    /// many direction marks bring the app down here too (found by imp, 2026-12-23).
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { client is NSSearchField ? searchEditor : nil }

    @objc func focusSearch(_ sender: Any?) {
        guard pane != .settings, let s = searchItem else { return }
        if #available(macOS 14.0, *) { s.beginSearchInteraction() }
        window?.makeFirstResponder(s.searchField)
    }

    func open(pane p: Pane) {
        guard p != pane else { return }
        pane = p
        order = []
        query = ""
        searchItem?.searchField.stringValue = ""
        reload()
        if p == .settings, QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
    }

    // MARK: menus

    /// The right-click on an item: the panel's menu, in its one order (menu.swift); in Recently Deleted, Finder's Trash
    /// menu (Put Back, Delete Immediately…).
    func itemMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ a: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) {
            let it = m.addItem(withTitle: t, action: a, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods
            it.target = self
        }
        if pane == .deleted {
            add(L("Put Back"), #selector(putBack(_:)))
            add(L("Delete Immediately…"), #selector(deleteImmediately(_:)), "\u{8}")
            return m
        }
        return makeItemMenu(picked, target: self, verbs: Self.verbs, keys: store.keys, openWith: openWithMenu(), store: store, pastes: false)
    }

    static let verbs = ItemVerbs(paste: #selector(pasteIntoApp(_:)), pastePlain: #selector(pastePlainIntoApp(_:)), copy: #selector(copy(_:)),
                                 copyPlain: #selector(copyAsPlainText(_:)), share: #selector(shareFromMenu(_:)),
                                 openInBrowser: #selector(openInBrowserFromMenu(_:)), showInFinder: #selector(showInFinderFromMenu(_:)),
                                 showInBrowser: #selector(showInBrowserFromMenu(_:)),
                                 delete: #selector(moveToRecentlyDeleted(_:)))

    /// The right-click on empty space, as Finder's: the views, Sort By, Show View Options.
    func emptyMenu() -> NSMenu {
        let m = NSMenu()
        for v in ViewMode.allCases {
            let it = m.addItem(withTitle: v.title, action: [#selector(showIcons(_:)), #selector(showList(_:)), #selector(showGallery(_:))][ViewMode.allCases.firstIndex(of: v)!], keyEquivalent: String(v.rawValue))
            it.target = self
            v.dress(it)
        }
        m.addItem(.separator())
        let s = m.addItem(withTitle: L("Sort By"), action: nil, keyEquivalent: "")
        s.submenu = sortMenu()
        m.addItem(.separator())
        let o = m.addItem(withTitle: L("Show View Options"), action: #selector(showViewOptions(_:)), keyEquivalent: "j")
        o.target = self
        return m
    }

    func sortMenu() -> NSMenu {
        let m = NSMenu()
        for k in SortKey.allCases {
            let it = m.addItem(withTitle: k.title, action: #selector(sortBy(_:)), keyEquivalent: "")
            it.representedObject = k.rawValue
            it.target = self
        }
        return m
    }

    private var shareAnchor: NSView?
    @objc func shareFromMenu(_ sender: Any?) {
        let items = shareItems()
        guard !items.isEmpty, let v = content.items?.anchorView(for: order.last) ?? content.view as NSView? else { return }
        NSSharingServicePicker(items: items).show(relativeTo: v.bounds, of: v, preferredEdge: .maxY)
    }

    func shareItems() -> [Any] { entryShareItems(picked, store: store) }

    func openWithMenu() -> NSMenu { makeOpenWithMenu(picked, store: store, target: self, action: #selector(openWith(_:))) }

    @objc func openWith(_ it: NSMenuItem) {
        guard let (app, e) = it.representedObject as? (URL, Entry) else { return }
        openEntry(e, with: app, store: store)
    }

    func validateMenuItem(_ it: NSMenuItem) -> Bool {
        let list = pane != .settings
        switch it.action {
        case #selector(copy(_:)), #selector(copyAsPlainText(_:)), #selector(shareFromMenu(_:)):
            return list && pane != .deleted && !order.isEmpty
        case #selector(moveToRecentlyDeleted(_:)), #selector(quickLook(_:)):
            return list && !order.isEmpty
        case #selector(putBack(_:)), #selector(deleteImmediately(_:)):
            return pane == .deleted && !order.isEmpty
        case #selector(selectAll(_:)): return list && !shown.isEmpty
        case #selector(showIcons(_:)): it.state = mode == .icons && list ? .on : .off; return true
        case #selector(showList(_:)): it.state = mode == .list && list ? .on : .off; return true
        case #selector(showGallery(_:)): it.state = mode == .gallery && list ? .on : .off; return true
        case #selector(sortBy(_:)): it.state = (it.representedObject as? String) == sort.rawValue ? .on : .off; return list
        case #selector(showViewOptions(_:)):
            it.title = ViewOptions.shared.isVisible ? L("Hide View Options") : L("Show View Options")
            return true
        default: return true
        }
    }

    /// Items that act on a selection follow it; in Settings the list's tools step aside, as the approved mockup
    /// shows the settings pane with its title alone.
    func validateToolbar() {
        for it in toolbar?.items ?? [] {
            switch it.itemIdentifier {
            case .share: it.isEnabled = pane != .settings && pane != .deleted && !order.isEmpty
            default: break
            }
            if #available(macOS 15.0, *), [.view, .sortBy, .share, .search].contains(it.itemIdentifier) {
                it.isHidden = pane == .settings
            } else if [.view, .sortBy, .search].contains(it.itemIdentifier) {
                it.isEnabled = pane != .settings
            }
        }
    }
}

// MARK: the window and Quick Look

final class BrowserWindow: NSWindow, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var owner: BrowserController?
    private var previewURLs: [URL] = []
    private var previewIDs: [Int64] = []   // whose each of them is: an entry of several files or pictures gives several
    /// One file per entry for as long as the window lives: Quick Look finds the item again by its URL to zoom out of
    /// its picture (a new temporary file on every call made it fade in instead; test machine, 2026-11-14).
    private var files: [Int64: (digest: String, urls: [URL])] = [:]   // the digest: an edited text is another file

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Leave frames within the screen alone so macOS tiling halves (which reach a few pt past visibleFrame) are not trimmed.
        if let s = screen ?? self.screen, s.frame.contains(frameRect) { return frameRect }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        refreshPreviewItems()
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil; panel.delegate = nil
        // A password's text was made a file only to be looked at: it goes with the look, not a day later.
        // A minute later: its own Open With button may have handed the file to another app.
        let gone = concealed.flatMap { id in (files.removeValue(forKey: id)?.urls ?? []).filter { $0.path.contains("/paste/\(id)_") } }
        concealed = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            for d in gone.map({ $0.deletingLastPathComponent() }) where OpenWith.saved(d).files.isEmpty && !OpenWith.worked(d) { try? FileManager.default.removeItem(at: d) }
        }
    }
    private var concealed: Set<Int64> = []

    /// What Quick Look shows: the picked items in pick order, each as a real file (a text as a .txt or .rtf, made in
    /// paste/, which lives 24 h; Quick Look has an Open With button of its own, and what is saved there comes back: openwith.swift); the one under the cursor first when it is picked.
    func refreshPreviewItems() {
        previewURLs = []; previewIDs = []
        guard let o = owner else { return }
        for e in o.picked {
            var urls = files[e.id].flatMap { $0.digest == e.digest && $0.urls.allSatisfy {   // one written in since is not what the entry holds (Revert to Original)
                let d = $0.deletingLastPathComponent()
                return FileManager.default.fileExists(atPath: $0.path) && !(OpenWith.isFolder(d) && (OpenWith.worked(d) || !OpenWith.saved(d).files.isEmpty))
            } ? $0.urls : nil }
            if urls == nil { urls = entryFiles(e, store: o.store, forOpening: true, toEdit: true, looked: true); files[e.id] = (e.digest, urls!) }
            if e.concealed { concealed.insert(e.id) }
            previewURLs += urls!
            previewIDs += urls!.map { _ in e.id }
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { previewURLs[i] as NSURL }

    /// Quick Look zooms out of the item's picture and back into it (its own motion, Apple's).
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let o = owner, let u = item.previewItemURL, let i = previewURLs.firstIndex(of: u),
              let r = o.content.items?.pictureRect(for: previewIDs[i]) else { return .zero }
        return r
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle e: NSEvent!) -> Bool {
        // The arrows move the selection in the view under Quick Look, as in Finder.
        if e.type == .keyDown, [123, 124, 125, 126].contains(e.keyCode), let v = owner?.content.items?.keyView {
            v.keyDown(with: e)
            return true
        }
        return false
    }
}

extension NSToolbarItem.Identifier {
    static let view = Self("view"), sortBy = Self("sort"), share = Self("share"), search = Self("search")
}

extension BrowserController: NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate, NSSearchFieldDelegate {
    /// The one set (his word 2026-12-10): Sidebar · title · View · Sort By · Share · Search, as Finder's.
    static let toolbarItems: [NSToolbarItem.Identifier] = [.toggleSidebar, .sidebarTrackingSeparator, .view, .sortBy, .flexibleSpace, .share, .search]

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.toolbarItems }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.toolbarItems }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .view:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: ViewMode.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title)! },
                                       selectionMode: .selectOne, labels: ViewMode.allCases.map(\.title), target: self, action: #selector(viewSwitched(_:)))
            g.label = L("View")
            g.paletteLabel = L("View")
            g.controlRepresentation = .automatic
            g.selectedIndex = ViewMode.allCases.firstIndex(of: mode) ?? 0
            if flag { viewItem = g }
            return g
        case .sortBy:
            let it = NSMenuToolbarItem(itemIdentifier: id)
            it.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: L("Sort By"))
            it.label = L("Sort By"); it.paletteLabel = L("Sort By")
            it.menu = flag ? sortMenu() : NSMenu()
            it.showsIndicator = true
            return it
        case .share:
            let it = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            it.label = L("Share"); it.paletteLabel = L("Share")
            it.delegate = self
            it.autovalidates = false
            return it
        case .search:
            let it = NSSearchToolbarItem(itemIdentifier: id)
            it.label = L("Search"); it.paletteLabel = L("Search")
            it.searchField.placeholderString = L("Search")
            it.searchField.target = self
            it.searchField.action = #selector(search(_:))
            it.searchField.sendsSearchStringImmediately = true
            it.searchField.delegate = self
            if flag { searchItem = it }
            return it
        default:
            return nil
        }
    }

    func toolbarWillAddItem(_ n: Notification) {
        validateToolbar()
        if (n.object as? NSToolbar) === toolbar { settleBarSoon() }
    }

    func items(for item: NSSharingServicePickerToolbarItem) -> [Any] { shareItems() }
}

/// Off-screen toolbar sizer (same method as Merum's Sizer): measures the narrowest width at which every toolbar item
/// stays out of the » overflow and NSSearchToolbarItem stays a field rather than folding to a magnifier.
final class BrowserSizer: NSObject, NSToolbarDelegate {
    private weak var owner: BrowserController?
    private var ids: [NSToolbarItem.Identifier] = []
    private var window: NSWindow?
    private var split: NSSplitViewController?
    private var cachedSignature: String?
    private var cachedNeed: Need?
    static let widest: CGFloat = 2400

    struct Need { var content: CGFloat; var barHeight: CGFloat; var perSidebar: CGFloat = 0 }

    init(owner: BrowserController) { self.owner = owner }

    func measure() -> Need {
        guard let owner, let bar = owner.toolbar else { return Need(content: BrowserController.toolbarMinimum, barHeight: 52) }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let sig = "1 | " + bar.items.map(\.itemIdentifier.rawValue).joined(separator: ",")
            + " | \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) | \(NSFont.systemFontSize) \(NSFont.smallSystemFontSize)"
        if cachedSignature == sig, let cachedNeed { return cachedNeed }
        let need = measured(bar)
        cachedSignature = sig
        cachedNeed = need
        return need
    }

    private func measured(_ bar: NSToolbar) -> Need {
        let side = BrowserController.sidebarMin
        let w = twin(bar.items.map(\.itemIdentifier))
        guard let split else { return Need(content: BrowserController.toolbarMinimum, barHeight: 52) }
        split.splitViewItems[0].isCollapsed = false
        let shown = narrowest(w) { w.layoutIfNeeded(); split.splitView.setPosition(side, ofDividerAt: 0) }
        let sideWidth = split.splitViewItems[0].viewController.view.frame.width
        let most = BrowserController.sidebarMax
        let shownWide = narrowest(w, from: most + 50) { w.layoutIfNeeded(); split.splitView.setPosition(most, ofDividerAt: 0) }
        let wideWidth = split.splitViewItems[0].viewController.view.frame.width
        split.splitViewItems[0].isCollapsed = true
        let hidden = narrowest(w) {}
        split.splitViewItems[0].isCollapsed = false
        let baseSide = sideWidth > 0 ? sideWidth : side
        let contentAtMin = shown - baseSide
        let content = max(contentAtMin, hidden - side, 200).rounded(.up)
        let contentWide = shownWide - (wideWidth > side ? wideWidth : most)
        let perSidebar = wideWidth > side + 1 ? max(0, (contentWide - contentAtMin) / (wideWidth - baseSide)) : 0
        let barHeight = max(38, (w.frame.height - w.contentLayoutRect.height).rounded(.up))
        return Need(content: content, barHeight: barHeight, perSidebar: perSidebar)
    }

    private func narrowest(_ w: NSWindow, from start: CGFloat = 120, _ settle: () -> Void) -> CGFloat {
        var lo: CGFloat = start, hi: CGFloat = Self.widest
        func look(_ width: CGFloat) -> Look {
            var f = w.frame; f.size.width = width
            w.setFrame(f, display: false)
            settle()
            w.layoutIfNeeded()
            return Look(w)
        }
        let whole = look(hi)
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded()
            if look(mid).holds(whole) { hi = mid } else { lo = mid }
        }
        func grown(_ width: CGFloat) -> Bool {
            _ = look(lo); guard look(width).holds(whole) else { return false }
            _ = look(Self.widest); return look(width).holds(whole)
        }
        guard !grown(hi) else { return hi + 1 }
        var below = hi, step: CGFloat = 2
        var above = min(hi + step, Self.widest)
        while above < Self.widest && !grown(above) { below = above; step *= 2; above = min(hi + step, Self.widest) }
        while above - below > 1 {
            let mid = ((below + above) / 2).rounded()
            if grown(mid) { above = mid } else { below = mid }
        }
        return above + 1
    }

    private struct Look {
        var items = 0
        var searchField = true
        init(_ w: NSWindow) {
            guard let tb = w.toolbar else { return }
            let spacers: Set<NSToolbarItem.Identifier> = [.flexibleSpace, .space, .sidebarTrackingSeparator]
            items = (tb.visibleItems ?? []).filter { !spacers.contains($0.itemIdentifier) }.count
            for case let s as NSSearchToolbarItem in tb.items where s.searchField.isHiddenOrHasHiddenAncestor { searchField = false }
        }
        func holds(_ whole: Look) -> Bool { items >= whole.items && (searchField || !whole.searchField) }
    }

    private func twin(_ items: [NSToolbarItem.Identifier]) -> NSWindow {
        if let window, ids == items { return window }
        ids = items
        if let window, let tb = window.toolbar {
            while !tb.items.isEmpty { tb.removeItem(at: 0) }
            for (i, id) in items.enumerated() { tb.insertItem(withItemIdentifier: id, at: i) }
            return window
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.titleVisibility = .visible
        w.title = L("Recently Deleted")
        let s = NSSplitViewController()
        let a = NSViewController(); a.view = NSView()
        let b = NSViewController(); b.view = NSView()
        let side = NSSplitViewItem(sidebarWithViewController: a)
        side.minimumThickness = BrowserController.sidebarMin
        side.maximumThickness = BrowserController.sidebarMax
        side.canCollapse = true
        let main = NSSplitViewItem(viewController: b)
        main.minimumThickness = 10
        s.addSplitViewItem(side); s.addSplitViewItem(main)
        w.contentViewController = s
        w.minSize = NSSize(width: 50, height: 50)
        let tb = NSToolbar(identifier: "Copia Measure")
        tb.delegate = self
        tb.displayMode = owner?.toolbar?.displayMode ?? .iconOnly
        tb.allowsUserCustomization = false
        tb.autosavesConfiguration = false
        w.toolbar = tb
        w.toolbarStyle = .unified
        w.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 500), display: false)
        window = w; split = s
        return w
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let owner, let bar = owner.toolbar else { return nil }
        return owner.toolbar(bar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: false)
    }
}
