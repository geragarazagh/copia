// The running app: the history store, the clipboard monitor, the panel and its key ⌥⌘C. Nothing in the Dock or the
// menu bar. Since 0.8 it sends one key, ⌘V, to the app the person pastes into (paste.swift), which takes Privacy &
// Security > Accessibility; without it everything else works and Return copies.
import AppKit
import Carbon.HIToolbox

/// Trial flags (main.swift lists them): here, since the tests build every file but main.swift.
#if TRIALS
let trial = CommandLine.arguments.contains("--trial")
#else
/// A release (signed with a Developer ID) has no trial switches: --trial's mouse FIFO would let any program click
/// Copia's Paste (security pass 2026-11-15). `build` sets TRIALS only for a build signed ad hoc, `test` always.
let trial = false
#endif
let trialDisplay: UInt32? = CommandLine.arguments.firstIndex(of: "--display").flatMap {
    $0 + 1 < CommandLine.arguments.count ? UInt32(CommandLine.arguments[$0 + 1]) : nil }

/// COPIA_TRACE=1: every key and click a window of the app gets, on stderr (trials).
/// COPIA_TRIAL_DENY=1 in a trial: as if pasting were not allowed (paste.swift).
let trialDeny = trial && ProcessInfo.processInfo.environment["COPIA_TRIAL_DENY"] != nil
let traceEvents = ProcessInfo.processInfo.environment["COPIA_TRACE"] != nil

/// The screen of the trial display, when one is given.
func trialScreen() -> NSScreen? {
    guard let id = trialDisplay else { return nil }
    return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
}

/// Where a trial's mouse is (screen points), set by the trial's own events (App.listenForTrialMouse): the session's
/// real pointer does not move with them. Nil outside trials.
nonisolated(unsafe) var trialPointer: NSPoint?
nonisolated(unsafe) var trialDown: (Int, NSPoint)?

/// The global keys macOS would not give Copia: Settings says so in red, as it says clashes. Nothing said it before.
nonisolated(unsafe) var refusedKeys: [String] = []

/// The Carbon hot key's callback is a C function: it reaches the app through this.
nonisolated(unsafe) var hotKeyAction: (() -> Void)?
nonisolated(unsafe) var queueKeyAction: (() -> Void)?

/// Sparkle (updates.swift), set by main.swift; nil in the tests, which build without it.
struct Updater { let start: () -> Void, check: () -> Void, opened: () -> Void }
nonisolated(unsafe) var updater: Updater?

/// Started by a person (Finder, Spotlight, `open`): no login start, no background start, no test or trial flag.
let openedByPerson = !CommandLine.arguments.contains { ["--background", "--login", "--trial", "--show", "--browser", "--data",
                                                       "--quit-after", "--display", "--queue"].contains($0) }

/// The wake-up `copia-cli` posts after writing a request (cli.swift, App.listenForCLI).
let copiaCLINote = Notification.Name("com.geragaraza.copia.cli")

final class App: NSObject, NSApplicationDelegate {
    let store: Store
    let monitor = Monitor()
    var panel: PanelController!
    var browser: BrowserController!
    var queue: PasteQueue!
    var shelf: Shelf!
    let paster = Paster()
    private var hotKey: EventHotKeyRef?
    private var queueHotKey: EventHotKeyRef?
    private var handlerInstalled = false
    private var lastOtherApp: String?
    private let prepQueue = DispatchQueue(label: "com.geragaraza.copia.prepare", qos: .utility)
    private var housekeeping: Timer?
    private var lastPaste: ([Int64], Bool)?   // what the paste under way holds, and whether as plain text
    private var reloadQueued = false   // a reload after copies is already on its way (monitor.onCopy)

    init(store: Store) {
        self.store = store
        super.init()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // A trial names its own screen; should that screen be gone, nothing may open on another one (2026-11-14:
        // a trial's virtual display vanished mid-run and the panel opened on the person's screen for 3 s).
        if trialDisplay != nil && trialScreen() == nil {
            FileHandle.standardError.write(Data("No display \(trialDisplay!): not opening anything\n".utf8))
            exit(3)
        }
        Store.dropHalves(in: store.dir)
        OpenWith.takeBack(store)
        panel = PanelController(store: store, monitor: monitor)
        queue = PasteQueue(store: store)
        queue.monitor = monitor
        monitor.settled = { [weak self] in self?.queue.clipboardRead() }
        store.edited = { [weak self] _ in self?.queue.checkNext() }
        store.removed = { [weak self] ids in self?.queue.removed(ids) }
        store.onDamage = { [weak self] in DispatchQueue.main.async { self?.mend() } }
        // Read whole before anything is cleaned out of it by age.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, dir = store.dir] in
            let bad = Store.isDamaged(in: dir)
            DispatchQueue.main.async {
                guard let self else { return }
                if bad { self.store.setDamaged(); self.mend() }
                let settled = self.cleanByAge()
                // After it, so that the files made of what has just gone go too; an entry that cannot be read is not one that is gone.
                if !self.store.damaged { Copia.cleanPasteFolder(self.store, launch: true, held: trial ? [] : Copia.filesOnClipboard(), byAge: settled) }
                self.copyIfDue()
            }
        }
        shelf = Shelf(queue: queue, store: store)
        panel.copied = { [weak self] ids, plain in self?.queue.add(ids, plain: plain) }
        browser = BrowserController(store: store, monitor: monitor)
        browser.copied = { [weak self] ids, plain in self?.queue.add(ids, plain: plain) }
        // Nothing was pasted: the picks were only copied, and a copy joins an open queue; without that it stood still behind them.
        paster.missed = { [weak self] in
            guard let self, let (ids, plain) = self.lastPaste else { return }
            self.lastPaste = nil
            self.queue.add(ids, plain: plain)
            // Copia's own window was in front, or the app that was has quit: the big window says what became of the picks.
            if self.browser.isVisible { self.browser.flashStatus(String(format: L("Copied: %@"), counted(ids.count, "object|objects"))) }
        }
        // Turned off since it was allowed: explained anew, as the first time.
        Paster.refused = { [weak self] in self?.store.removeSetting("asked.paste"); self?.paster.denied() }
        paster.denied = { [weak self] in self?.paster.missed(); self?.explainPasting() }
        paster.after = { [weak self] in self?.lastPaste = nil; self?.queue.resume() }
        panel.pasteInto = { [weak self] app in self?.lastPaste = self?.panel.lastPasted; self?.paster.paste(into: app) }
        // The big window's Paste: into the app that was in front before Copia's window.
        browser.pasteInto = { [weak self] in
            guard let self, let id = self.lastOtherApp else { return }
            self.lastPaste = self.browser.lastPasted
            self.paster.paste(into: NSRunningApplication.runningApplications(withBundleIdentifier: id).first)
        }
        browser.onKeysChange = { [weak self] in guard let self else { return }; self.panel.keys = self.store.keys }
        browser.allowPasting = { [weak self] in self?.explainPasting(again: true) }
        panel.clearHistory = { [weak self] in
            self?.panel.hide()
            self?.browser.show(.all)
            self?.browser.clearHistory()
        }
        browser.panelReload = { [weak self] in self?.panel.reload() }
        browser.onPlaceChange = { [weak self] p, s in self?.panel.setPlace(p, on: s) }
        panel.afterChange = { [weak self] in if self?.browser.isVisible == true { self?.browser.reload() } }
        browser.onHotKeyChange = { [weak self] in
            guard let self, !trial else { return }
            self.unregisterHotKey()
            self.registerHotKey()
        }
        panel.openBrowser = { [weak self] p in self?.panel.hide(); self?.browser.show(p) }
        // One window, no tabs: AppKit would add Show Tab Bar and the tab items to View and Window (seen on 27.2).
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = makeMainMenu(settings: #selector(openSettings), target: self)

        // The copying app, when it does not say so itself: the app in front, or, when the panel is in front, the one
        // before it (Pesty's lesson: the poll lags the copy).
        lastOtherApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                          queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            if id != Bundle.main.bundleIdentifier { self?.lastOtherApp = id }
            self?.takeBack()   // the app saved in was left
        }
        monitor.frontApp = { [weak self] in
            let f = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            return f == Bundle.main.bundleIdentifier ? self?.lastOtherApp : f
        }
        monitor.onCopy = { [weak self] in self?.prepareCopy($0) }
        // A link's icon fetched after its copy (icons.swift): never in a trial, which must not reach the network.
        if !trial {
            SiteIcons.shared.store = store
            SiteIcons.shared.changed = { [weak self] id in Thumbs.shared.forget(id); self?.reloadSoon() }
        }
        // Text in copied pictures, read on this Mac in a background process (picturetext.swift); a search on screen is run
        // again when a picture's text comes, so a match shows up while the person looks.
        PictureText.shared.found = { [weak self] _ in
            guard let self else { return }
            // Only a search on screen: a hidden panel keeps its last query until it opens, and opening clears it.
            if (self.panel.isVisible && !self.panel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                || (self.browser.isVisible && !self.browser.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                self.reloadSoon()
            }
        }
        store.restored = { _ in PictureText.shared.restored() }
        PictureText.shared.start(store: store)
        if !trial { monitor.start() }
        listenForCLI()
        if trial { listenForTrialMouse() }

        hotKeyAction = { [weak self] in
            guard let self else { return }
            if !self.panel.isVisible { self.takeBack() }   // saved, and the editor still in front
            self.panel.toggle()
        }
        queueKeyAction = { [weak self] in self?.queueKey() }
        if !trial { registerHotKey() }
        if CommandLine.arguments.contains("--show") { panel.show() }
        // --queue: the paste queue open at launch; in a trial it also watches the clipboard (the agents' own session's
        // clipboard, never his), so a trial copies and pastes for real. COPIA_TRIAL_KEYS=1, in a trial only: keys sent
        // to a process from outside do not reach the session's «last key» clock, so every ask counts as a paste.
        if CommandLine.arguments.contains("--queue") {
            if trial {
                monitor.start()
                if ProcessInfo.processInfo.environment["COPIA_TRIAL_KEYS"] != nil { queue.sinceKey = { 0 } }
            }
            shelf.open()
        }
        if let i = CommandLine.arguments.firstIndex(of: "--browser") {
            let p = i + 1 < CommandLine.arguments.count ? Pane(rawValue: CommandLine.arguments[i + 1]) : nil
            browser.show(p)
        }
        // Opened by a person, as a second opening does (applicationShouldHandleReopen): the big window. A login or
        // background start shows nothing.
        if openedByPerson { browser.show(.all) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.shelf.deck.displaysChanged()
            if self.panel.isVisible { self.panel.hide() }   // it opens anew where the pointer is
        }
        // «Today» over yesterday's copies, in a window left open overnight.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadSoon() }
        if !trial { updater?.start() }   // the daily check; never in a trial

        // Every hour: what the keep-history setting and Recently Deleted let go, and paste files older than a day.
        housekeeping = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            guard let self else { return }
            takeBack()
            let settled = cleanByAge()
            // An open queue's own promise is not read: reading it counts as a paste.
            Copia.cleanPasteFolder(store, launch: false, held: queue.isOpen ? queue.promisedFiles : Copia.filesOnClipboard(), byAge: settled)
            copyIfDue()
        }
    }

    /// A damaged history file is put right from the day's copy; without one both windows say that it is damaged.
    private func mend() {
        if store.damaged, store.mend() { queue.checkNext() }
        panel.updateFacts()
        reloadSoon()
    }

    private var copying = false
    private func copyIfDue() {
        guard !copying, store.copyDue() else { return }
        copying = true
        DispatchQueue.global(qos: .utility).async { [weak self, dir = store.dir] in
            let made = Store.writeCopy(in: dir), bad = !made && Store.isDamaged(in: dir)
            DispatchQueue.main.async {
                self?.copying = false
                if made { self?.store.keepCopy() } else { Store.dropHalves(in: dir) }
                if bad { self?.store.setDamaged(); self?.mend() }   // found by the day's look, before anything ran into it
            }
        }
    }

    /// What has grown older than Keep History and Recently Deleted keep. A window left open showed it still, and copying it
    /// emptied the clipboard. False while the clock is not trusted.
    private func cleanByAge() -> Bool {
        guard store.clockSettled() else { return false }
        if store.purge() { reloadSoon(); queue.checkNext() }
        return true
    }

    /// A copy read off the clipboard: made ready off the main thread (images become PNG files there), then stored on it.
    private func prepareCopy(_ snap: Snapshot) {
        let dir = store.dir
        prepQueue.async {
            let made = prepare(snap, dir: dir)
            self.readyLock.lock(); self.ready.append((snap, made)); self.readyLock.unlock()
            DispatchQueue.main.async { self.storeReady() }
        }
    }
    private let readyLock = NSLock()
    private var ready: [(Snapshot, (Entry, [[Rep]])?)] = []

    private func storeReady() {
        readyLock.lock(); let some = ready; ready = []; readyLock.unlock()
        for (snap, made) in some {
            // Nothing in it, or its picture could not be written; not stored (Store.add): a full disk, mostly.
            guard let (e, items) = made else { panel.notKept = snap.items.contains { !$0.isEmpty }; continue }
            let id = store.add(e, items)
            panel.notKept = id == 0
            guard id != 0 else { continue }
            queue.add([id])
            if e.kind == .link, let saved = store.entry(id) { SiteIcons.shared.want(saved) }
            PictureText.shared.want(id, kind: e.kind)
            reloadSoon()
        }
    }

    /// What was saved in another app after Open With (openwith.swift).
    private func takeBack() {
        let (changed, soon) = OpenWith.takeBack(store)
        if soon { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.takeBack() } }
        guard !changed.isEmpty else { return }
        for id in changed {
            Thumbs.shared.forget(id)
            if let e = store.entry(id) { PictureText.shared.want(id, kind: e.kind) }
        }
        reloadSoon()
    }

    /// One reload for a run of changes: each reload reads every entry, its whole text too, so a storm of 60 copies a
    /// second read the store 60 times a second on the main thread (stress runs 2026-11-27). The changes of a run are
    /// already queued on the main thread, so the reload goes after the last of them.
    private func reloadSoon() {
        guard !reloadQueued else { return }
        reloadQueued = true
        DispatchQueue.main.async {
            self.reloadQueued = false
            // Hidden, the panel reads the history when it opens; until then every copy read and laid out all of it for nobody.
            if self.panel.isVisible { self.panel.reload() }
            if self.browser.isVisible { self.browser.reload() }
        }
    }

    /// Opening the app again (Finder, Spotlight, Launchpad) shows the big window at the pane last used; ⌘, opens it
    /// at Settings (clipboard.md, «His pick»). Closing every window leaves the app running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Always the history, All: 0.4 reopened the pane last used, so after ⌘, it opened on Settings (his review).
        browser.show(.all)
        updater?.opened()   // an update found while nobody looked comes forward now
        return false
    }

    @objc func checkForUpdates() { updater?.check() }

    /// The Paste Queue key: rows picked in the panel or in the big window in front go into the queue, which opens for them;
    /// with nothing picked it opens or closes the queue.
    func queueKey() {
        if let ids = panel.picksForQueue() ?? browser.picksForQueue() { shelf.take(ids) } else { shelf.toggle() }
    }

    /// Pasting needs Accessibility (paste.swift). The first time Return finds it off, Copia says once what it is for and
    /// lets macOS ask; until it is on, Return copies and the person presses ⌘V. From Settings («Allow…») it asks again,
    /// or opens the Accessibility list when macOS has already asked once.
    func explainPasting(again: Bool = false) {
        let asked = store.setting("asked.paste") == "1"
        if asked && !again { return }
        if asked {
            _ = CGRequestPostEventAccess()   // keeps Copia in the list when it was taken out
            Paster.openAccessibilitySettings()
            return
        }
        store.setSetting("asked.paste", "1")
        // From the run loop, not from the main queue this is called on: the queue stands still while its block runs, so every
        // copy made with the question on screen waited for the answer, and one written over meanwhile was lost.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.askToPaste() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func askToPaste() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("Allow Copia to paste for you?")
        a.informativeText = L("Return pastes what you picked into the app you were in: Copia puts it on the clipboard and presses ⌘V there. macOS lets an app press keys only when it is turned on in System Settings > Privacy & Security > Accessibility.\n\nUntil then, Return copies: press ⌘V to paste. Copia presses only ⌘V, only when you paste, and never reads what you type.")
        a.addButton(withTitle: L("Continue"))
        a.addButton(withTitle: L("Not Now"))
        let r = a.runModal()
        // Back to the app the person was in, unless Copia's own window is open.
        if !browser.isVisible { NSApp.hide(nil) }
        if r == .alertFirstButtonReturn, !CGRequestPostEventAccess() {
            // macOS shows its own question («Open System Settings» / «Deny») the first time it is asked; when it has
            // been answered before it shows nothing, so the list itself opens.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let asking = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.accessibility.universalAccessAuthWarn" }
                if !asking && !Paster.allowedHere() { Paster.openAccessibilitySettings() }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func openSettings() { panel.hide(); browser.show(.settings) }

    func applicationWillTerminate(_ n: Notification) {
        panel.preview.save()   // a text being edited in the preview (⌘Q there quits through the main menu)
        panel.preview.closeWarm()
        browser.saveLayout()
        // Copies on their way into the history: the one on the clipboard, and those being made ready.
        if !trial, let s = monitor.lastCopy() { prepareCopy(s) }
        let made = DispatchSemaphore(value: 0)
        prepQueue.async { made.signal() }
        _ = made.wait(timeout: .now() + 3)
        storeReady()
        queue.close()   // a promise dies with the app: what waits on the clipboard is written out as ordinary data
    }

    /// ⌥⌘C by default, his key (ClipBook's, used daily); set in Settings, kept in the database's settings. Carbon's
    /// RegisterEventHotKey needs no permission.
    @discardableResult
    func registerHotKey() -> OSStatus {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // The handler once; the key itself may be registered again after a change in Settings.
        if !handlerInstalled { handlerInstalled = true; InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
            var hk = EventHotKeyID()
            GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            DispatchQueue.main.async { (which == 2 ? queueKeyAction : hotKeyAction)?() }
            return noErr
        }, 1, &spec, nil, nil) }
        // 1: the panel; 2: the paste queue.
        let q = store.queueKey
        let second = RegisterEventHotKey(q.code, q.mods, EventHotKeyID(signature: OSType(0x434C_4950), id: 2), GetApplicationEventTarget(), 0, &queueHotKey)
        let k = store.hotKey
        let first = RegisterEventHotKey(k.code, k.mods, EventHotKeyID(signature: OSType(0x434C_4950), id: 1), GetApplicationEventTarget(), 0, &hotKey)   // 'CLIP'
        refusedKeys = (first == noErr ? [] : [k.text]) + (second == noErr ? [] : [q.text])
        return first
    }

    /// Trials in the agents' own login session (cs): mouse events posted to a process from outside are not routed to
    /// its windows (measured on 27.2, 2026-11-14), so a trial writes lines «down|up|drag|rdown|rup|move X Y [cmd|shift]» (screen
    /// points, top-left origin) into the FIFO trial-mouse in the data folder, and the app posts each event into its own
    /// queue, where it takes the same path as a real one (hit testing, context menus, the drag's tracking loop). Read
    /// on a thread of its own: a run-loop source would wait while a tracking loop runs. Only with --trial.
    private func listenForTrialMouse() {
        let fifo = store.dir.appendingPathComponent("trial-mouse").path
        unlink(fifo)
        guard mkfifo(fifo, 0o600) == 0 else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0   // here: the reading thread must never wait for the main one mid-drag
        Thread.detachNewThread {
            let types: [Substring: NSEvent.EventType] = ["down": .leftMouseDown, "up": .leftMouseUp, "drag": .leftMouseDragged,
                                                         "rdown": .rightMouseDown, "rup": .rightMouseUp, "move": .mouseMoved]
            while let h = FileHandle(forReadingAtPath: fifo) {
                let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
                h.closeFile()
                for line in text.split(separator: "\n") {
                    let f = line.split(separator: " ")
                    guard f.count >= 3, let t = types[f[0]], let x = Double(f[1]), let y = Double(f[2]) else { continue }
                    let mods: NSEvent.ModifierFlags = f.count > 3 && f[3] == "cmd" ? .command : f.count > 3 && f[3] == "shift" ? .shift : []
                    let p = NSPoint(x: x, y: top - y)
                    trialPointer = p
                    if t == .leftMouseDragged || t == .leftMouseUp {
                        // Straight from this thread (postEvent may be called from any thread): the main thread may be
                        // inside the drag's tracking loop, which does not run the main queue. A drag keeps going to the
                        // window it started in, as the window server does.
                        guard let (n, o) = trialDown, let e = NSEvent.mouseEvent(
                            with: t, location: NSPoint(x: p.x - o.x, y: p.y - o.y), modifierFlags: mods,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: n, context: nil, eventNumber: 0,
                            clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) else { continue }
                        NSApp.postEvent(e, atStart: false)
                    } else {
                        DispatchQueue.main.sync {
                            // The app's own front window under the point (the session's full-screen system windows lie
                            // over everything).
                            guard let w = NSApp.windows.filter({ $0.isVisible && $0.frame.contains(p) })
                                    .sorted(by: { ($0.level.rawValue, -$0.orderedIndex) > ($1.level.rawValue, -$1.orderedIndex) }).first,
                                  let e = NSEvent.mouseEvent(with: t, location: w.convertPoint(fromScreen: p), modifierFlags: mods,
                                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                             context: nil, eventNumber: 0, clickCount: 1,
                                                             pressure: t == .rightMouseUp ? 0 : 1) else { return }
                            if t == .leftMouseDown { trialDown = (w.windowNumber, w.frame.origin) }
                            NSApp.postEvent(e, atStart: false)
                        }
                    }
                    usleep(1000)
                }
            }
        }
    }

    // MARK: copia-cli

    /// What `copia-cli` asks of the running app (cli.swift): it writes a request file into the history's folder (0700,
    /// so only this user's own processes can, never a sandboxed app) and posts a distributed notification with nothing
    /// in it, which only wakes the app to read the folder; any app could post the notification, none can make it do
    /// anything. The answer goes into a reply file beside the request, then the request is removed (the CLI waits for
    /// that). Settings and history changes are made by the CLI in the database itself, as the window makes them; the
    /// app is asked to read them again («reload»).
    private var answering = false
    private func listenForCLI() {
        DistributedNotificationCenter.default().addObserver(forName: copiaCLINote, object: nil, queue: .main) { [weak self] _ in
            self?.answerCLI()
        }
        answerCLI()   // a request left from before a launch (`start` then a command)
    }

    private func answerCLI() {
        // Asking a fresh copy (pastingAllowed) runs the run loop, and the command posts its note again each second: the same
        // request must not be run twice.
        guard !answering else { return }
        answering = true
        defer { answering = false }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: store.dir.path)) ?? []
        // Replies whose command gave up waiting.
        for f in files where f.hasPrefix("cli-reply.") {
            let u = store.dir.appendingPathComponent(f)
            let made = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(made) > 60 { try? fm.removeItem(at: u) }
        }
        for f in files where f.hasPrefix("cli-request.") {
            let u = store.dir.appendingPathComponent(f)
            // A request older than the CLI's wait was left by a CLI that died: dropped, never run late (a stale «quit»
            // would end the next launch).
            let made = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard Date().timeIntervalSince(made) < 15, let text = try? String(contentsOf: u, encoding: .utf8) else { try? fm.removeItem(at: u); continue }
            let reply = runCLIRequest(text.split(separator: "\n").map(String.init))
            try? reply.write(to: store.dir.appendingPathComponent("cli-reply." + f.dropFirst("cli-request.".count)), atomically: true, encoding: .utf8)
            try? fm.removeItem(at: u)
        }
    }

    /// One request: its first line the command, the rest its arguments. Returns the reply's text.
    private func runCLIRequest(_ a: [String]) -> String {
        switch a.first ?? "" {
        case "reload":
            if !trial { unregisterHotKey(); registerHotKey() }
            panel.keys = store.keys
            queue.checkNext()   // copia-cli may have deleted what waits there
            browser.settingsChanged()
            panel.reload()
            if browser.isVisible { browser.reload() }
            return "ok"
        case "copied":   // copia-cli copy wrote the clipboard: as a copy made in a window
            let plain = a.contains("--plain"), ids = a.dropFirst().compactMap { Int64($0) }
            queue.add(ids, plain: plain)
            panel.reload()
            if browser.isVisible { browser.reload() }
            return "ok"
        case "show": takeBack(); panel.show(); return "ok"
        case "hide": panel.hide(); return "ok"
        case "window":
            panel.hide(); browser.show(a.count > 1 ? Pane(rawValue: a[1]) : .all)
            NSApp.activate(ignoringOtherApps: true)
            return "ok"
        case "close-window": browser.window?.close(); return "ok"
        case "queue":
            switch a.count > 1 ? a[1] : "toggle" {
            case "open": if !queue.isOpen { shelf.open() }
            case "close": if queue.isOpen { shelf.close() }
            default: shelf.toggle()
            }
            return queue.isOpen ? "open" : "closed"
        case "paste":
            let plain = a.contains("--plain")
            let picked = a.dropFirst().compactMap { Int64($0) }.compactMap(store.entry)
            guard !picked.isEmpty else { return "error: nothing to paste" }
            if plain {
                let t = Copia.plainText(picked, store: store)
                guard !t.isEmpty else { return "error: no plain text to paste" }
                let own = Copia.writePlain(t, concealed: picked.contains(where: \.concealed)); monitor.ownCount = own
            } else {
                guard !Copia.gone(picked, store: store) else { return "error: the file is not there any more" }
                let own = Copia.write(picked.map { ($0, store.reps($0.id)) }, store: store).count; monitor.ownCount = own
            }
            store.touch(picked.map(\.id))
            panel.reload()
            if browser.isVisible { browser.reload() }
            guard pastingAllowed() else {
                queue.add(picked.map(\.id), plain: plain)
                return "error: Paste into Apps is off: copied only (copia-cli allow-paste)"
            }
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else {
                queue.add(picked.map(\.id), plain: plain)
                return "error: Copia itself is in front: copied only"
            }
            lastPaste = (picked.map(\.id), plain)   // the panel's last one joined the queue in its place when this one missed
            paster.paste(into: front)
            return "ok"
        case "allow-paste":
            if pastingAllowed() { return "on" }
            // After the reply: the first time it is a modal alert, and run here it kept the CLI waiting past its 5 s.
            DispatchQueue.main.async { self.explainPasting(again: true) }
            return "asked"
        case "state":
            return "pasteIntoApps=\(pastingAllowed() ? "on" : "off")\nqueue=\(queue.isOpen ? "open" : "closed")\nqueueItems=\(queue.isOpen ? queue.left : 0)"
        case "update": updater?.check(); return "ok"
        case "quit":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return "ok"
        default: return "error: unknown request"
        }
    }

    /// Whether pasting is allowed, a fresh copy of Copia asked too: allowed while Copia runs, this process never learns of
    /// it, and copia-cli went on saying that pasting was off (paste.swift, «Grant without relaunch»). 70 ms, on request only.
    private func pastingAllowed() -> Bool {
        if paster.allowed() { return true }
        if paster.fresh() { Paster.allowedFresh = true; return true }
        return false
    }

    func unregisterHotKey() {
        if let h = hotKey { UnregisterEventHotKey(h); hotKey = nil }
        if let h = queueHotKey { UnregisterEventHotKey(h); queueHotKey = nil }
    }
}

/// The letter of a ⌘ shortcut whatever the keyboard layout. With a Cyrillic layout charactersIgnoringModifiers of
/// ⌘A is «ф», so the panel's and the preview's own shortcuts did nothing (measured on macOS 27.2 with the Russian
/// layout, 2026-11-14); menus avoid this by reading the key through the ASCII-capable layout, and so does this.
func shortcutKey(_ e: NSEvent) -> String {
    let raw = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if raw.unicodeScalars.allSatisfy(\.isASCII) { return raw }
    guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return raw }
    let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
    var dead: UInt32 = 0, len = 0
    var chars = [UniChar](repeating: 0, count: 4)
    let st = data.withUnsafeBytes { b in
        UCKeyTranslate(b.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), e.keyCode, UInt16(kUCKeyActionDown), 0,
                       UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
    }
    return st == noErr && len > 0 ? String(utf16CodeUnits: chars, count: len).lowercased() : raw
}
