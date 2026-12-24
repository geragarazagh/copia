// Copia (the name lives in ./build only; Clip until 2026-11-14): a clipboard history for macOS. Every copy is kept, any kind
// and any size, and given back one or many at once: pick several like files in Finder, ⌘C, and one ⌘V pastes them
// all, in the order they were picked. Network: Sparkle's daily update check (updates.swift), which asks before
// installing anything, and the icon of a copied link that brought none (icons.swift). Text in copied pictures is read on
// this Mac (picturetext.swift). Data: ~/.local/share/copia.
//
// Opened by a person it shows the big window; started at login (--login, from the agent in the bundle) or with
// --background it shows nothing and waits for ⌥⌘C.
//   --open-at-login on|off|status   the Settings switch from Terminal (an install script): prints the state, quits
//   --data DIR       keep the history in DIR instead (tests and trials)
//   --quit-after S   quit by itself after S seconds (a trial on a real screen must end without a person)
// Trial flags (Claude's checks on a virtual display of its own, never on the person's screen):
//   --display ID     windows open on the screen of this CGDirectDisplayID instead of the one with the pointer
//   --show           open the panel at launch; --browser [PANE] opens the big window (all, text, …, settings)
//   --queue          open the paste queue at launch (in a trial it also watches the session's clipboard)
//   --trial          no hot key, no clipboard watching, no login item change: nothing that touches the person's Mac
//   --appearance light|dark
import AppKit
import ServiceManagement

let args = CommandLine.arguments
func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

// --paste-to PID: a fresh copy that sends one ⌘V for Copia when Copia started before its Accessibility grant
// (paste.swift). It does nothing else and quits.
if let i = args.firstIndex(of: "--paste-to") { exit(Paster.freshCopy(args[(i + 1)...])) }

// --read-pictures [--check]: the process that reads the text in copied pictures for Copia (picturetext.swift): picture
// bytes in on stdin, text out on stdout, at background priority; it touches no file and quits when stdin closes.
if args.contains("--read-pictures") { PictureReader.serve(check: args.contains("--check")) }

// Open at Login: launchd starts this copy with --login; it starts the app through `open -g … --background` and exits,
// because launchd kills what it started when the agent is unregistered (dev/apps.md, «Open at Login»).
if args.contains("--login") {
    let me = Bundle.main.bundleIdentifier ?? ""
    // At login macOS may still be too busy to open anything: asked again, since nobody would see that the app is missing.
    for i in 0..<5 {
        if i > 0 { sleep(2) }
        // Opened meanwhile by somebody else: another `open` would only bring up its window.
        if NSRunningApplication.runningApplications(withBundleIdentifier: me).contains(where: { $0 != .current }) { exit(0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", Bundle.main.bundlePath, "--args", "--background"]
        if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { exit(0) } }
    }
    exit(1)
}

if let v = arg("--open-at-login") {   // on, off, or anything else to print the state
    do {
        if v == "on" { try loginItem.register() } else if v == "off" { try loginItem.unregister() }
    } catch { FileHandle.standardError.write(Data("Open at Login: \(error)\n".utf8)) }
    print(["notRegistered", "enabled", "requiresApproval", "notFound"][min(loginItem.status.rawValue, 3)])
    exit(v == "on" && loginItem.status != .enabled || v == "off" && loginItem.status == .enabled ? 1 : 0)
}

_ = MainActor.assumeIsolated { runCopiaCLI(args) }

// One copy at a time: two would record every copy twice.
if let me = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: me).contains(where: { $0 != .current }) {
    exit(0)
}

if let a = arg("--appearance") { NSApplication.shared.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua) }

let dataDir = arg("--data").map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/copia")

let store: Store
do {
    do { store = try Store(dir: dataDir) } catch {
        guard Store.mend(in: dataDir) else { throw error }   // damaged past opening, and the day's copy is there
        store = try Store(dir: dataDir)
    }
} catch {
    FileHandle.standardError.write(Data("Cannot open \(dataDir.path): \(error)\n".utf8))
    if arg("--data") == nil {   // the real app: it quit without a word (a trial or a test only prints)
        let a = NSAlert()
        a.messageText = "Copia can’t open its history."
        a.informativeText = "\((error as? Store.StoreError)?.message ?? error.localizedDescription)\n\(dataDir.path)"
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.activate(ignoringOtherApps: true)
        a.runModal()
    }
    exit(1)
}

if let s = arg("--quit-after").flatMap(Double.init) {
    DispatchQueue.main.asyncAfter(deadline: .now() + s) { exit(0) }
}

// Sparkle lives in updates.swift, which the tests do not build: the app reaches it through these.
updater = Updater(start: { MainActor.assumeIsolated { _ = Updates.shared } },
                  check: { MainActor.assumeIsolated { Updates.shared.check() } },
                  opened: { MainActor.assumeIsolated { Updates.shared.appOpened() } })

let app = NSApplication.shared
let delegate = App(store: store)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
