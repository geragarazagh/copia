// Command line interface for Copia: everything the window does, from a terminal or an agent (dev/apps.md, «CLI
// editions»: an app worked in a window keeps it and gets full command-line control beside it). Run as copia-cli (a
// symlink to Copia.app/Contents/MacOS/Copia) or as Copia with a command; `copia-cli --help` lists them.
//
// The history and the settings are read and written in the database as the window writes them; the running app is
// then asked to read them again, and what only the running app can do (the panel, the window, the Paste Queue,
// pasting into the app in front, Sparkle, quitting) is asked of it, through a request file in the history's folder
// and a distributed notification that only wakes it (App.listenForCLI in app.swift). Errors go to stderr, exit 1.
//
// Password-manager items (concealed = 1) are hidden from list/search/get/copy/paste unless --include-concealed is passed.
// Every CLI mode refuses to run if launched as its own responsible app/launchd job (answersForItself()).

import AppKit
import Carbon.HIToolbox
import ServiceManagement

private let copiaCliName = "copia-cli"

private let copiaAppBundle: Bundle = {
    // executableURL, not argv[0]: run by name from PATH (the Homebrew symlink) argv[0] is the bare name, and the bundle
    // three levels above it is the current folder's, not the app's (measured 2026-11-23: version 0, settings unread).
    let real = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let appURL = real.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return Bundle(url: appURL) ?? .main
}()

private func copiaAnswersForItself() -> Bool {
    typealias Lookup = @convention(c) (pid_t) -> pid_t
    let me = getpid()
    if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
        let r = unsafeBitCast(f, to: Lookup.self)(me)
        if r > 0 { return r == me }
    }
    return getppid() == 1
}

private func cliFail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(1)
}

private func cliJSON(_ obj: Any) -> Never {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
          let text = String(data: data, encoding: .utf8) else { cliFail("Could not encode JSON.") }
    print(text)
    exit(0)
}

private func cleanOneLine(_ s: String, limit: Int = 120) -> String {
    let flat = s.replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .filter { !($0.unicodeScalars.first?.properties.generalCategory == .control) }   // a terminal would obey them
        .trimmingCharacters(in: .whitespaces)
    if flat.count <= limit { return flat }
    return String(flat.prefix(limit - 1)) + "…"
}

/// A whole text for stdout: as it is into a pipe or a file; on a terminal without the control characters it would obey (a
/// text copied from anywhere could move the cursor over what was printed, or write the clipboard).
private func shownText(_ s: String) -> String {
    guard isatty(STDOUT_FILENO) != 0 else { return s }
    return String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }))
}

private func cliRunning() -> Bool {
    guard let id = copiaAppBundle.bundleIdentifier else { return false }
    return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != getpid() }
}

private func stripDataFlag(_ rest: [String]) -> (dir: URL, args: [String]) {
    var out: [String] = [], custom: String? = nil
    var i = 0
    while i < rest.count {
        if rest[i] == "--" { out += rest[i...]; break }   // what follows is text (search)
        if rest[i] == "--data", i + 1 < rest.count { custom = rest[i + 1]; i += 2 }
        else { out.append(rest[i]); i += 1 }
    }
    let dir = custom.map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/copia")
    return (dir, out)
}


// MARK: asking the running app

/// Writes a request for the running app, wakes it and waits for its reply (App.listenForCLI). nil: Copia is not
/// running or did not answer in time.
private func askApp(_ lines: [String], dir: URL, timeout: Double = 5) -> String? {
    guard cliRunning() else { return nil }
    let tag = "\(getpid())-\(Int(Date().timeIntervalSince1970 * 1000))"
    let req = dir.appendingPathComponent("cli-request." + tag), rep = dir.appendingPathComponent("cli-reply." + tag)
    let tmp = dir.appendingPathComponent(".cli-request." + tag)
    guard FileManager.default.createFile(atPath: tmp.path, contents: Data(lines.joined(separator: "\n").utf8),
                                         attributes: [.posixPermissions: 0o600]),
          (try? FileManager.default.moveItem(at: tmp, to: req)) != nil else { cliFail("Cannot write to \(dir.path).") }
    let end = Date().addingTimeInterval(timeout)
    var posted = Date.distantPast
    while FileManager.default.fileExists(atPath: req.path) && Date() < end {
        // Posted again each second until it is read: one sent while the app was still starting would be lost.
        if Date().timeIntervalSince(posted) >= 1 {
            DistributedNotificationCenter.default().postNotificationName(copiaCLINote, object: nil, userInfo: nil, deliverImmediately: true)
            posted = Date()
        }
        usleep(50_000)
    }
    if FileManager.default.fileExists(atPath: req.path) { try? FileManager.default.removeItem(at: req); return nil }
    let reply = (try? String(contentsOf: rep, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(at: rep)
    return reply
}

/// Asks the running app; Copia not running is an error for a command that needs it.
private func needApp(_ lines: [String], dir: URL) -> String {
    guard cliRunning() else { cliFail("Copia is not running (copia-cli start).") }
    guard let r = askApp(lines, dir: dir) else { cliFail("Copia did not answer.") }
    if r.hasPrefix("error: ") { cliFail(String(r.dropFirst(7))) }
    return r
}

/// After a change in the database: the running app reads it again (nothing to do when it is not running).
private func appReload(_ dir: URL) { _ = askApp(["reload"], dir: dir) }

// MARK: names on the command line

/// A key as typed: «opt+cmd+c», «ctrl+opt+c», «cmd+return», «⌥⌘C», «return», «cmd+delete», «f5».
func parseKey(_ raw: String) -> HotKey? {
    var s = raw.lowercased()
    var mods: UInt32 = 0
    for (sym, m) in [("⌃", controlKey), ("⌥", optionKey), ("⇧", shiftKey), ("⌘", cmdKey)] where s.contains(sym) {
        mods |= UInt32(m); s = s.replacingOccurrences(of: sym, with: "")
    }
    var parts = s.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard let last = parts.popLast() else { return nil }
    for p in parts {
        switch p {
        case "cmd", "command": mods |= UInt32(cmdKey)
        case "opt", "option", "alt": mods |= UInt32(optionKey)
        case "ctrl", "control": mods |= UInt32(controlKey)
        case "shift": mods |= UInt32(shiftKey)
        default: return nil
        }
    }
    let letters = "abcdefghijklmnopqrstuvwxyz"
    let letterCodes = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I,
                       kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
                       kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
    let digitCodesAll = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    let named: [String: Int] = [
        "return": kVK_Return, "↩": kVK_Return, "enter": kVK_Return, "space": kVK_Space, "tab": kVK_Tab, "⇥": kVK_Tab,
        "delete": kVK_Delete, "backspace": kVK_Delete, "⌫": kVK_Delete, "forwarddelete": kVK_ForwardDelete, "⌦": kVK_ForwardDelete,
        "escape": kVK_Escape, "esc": kVK_Escape, "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow,
        "down": kVK_DownArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote,
        "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, "-": kVK_ANSI_Minus,
        "=": kVK_ANSI_Equal, "`": kVK_ANSI_Grave,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    let code: Int
    if last.count == 1, let ch = last.first, let i = letters.firstIndex(of: ch) { code = letterCodes[letters.distance(from: letters.startIndex, to: i)] }
    else if last.count == 1, let d = last.first?.wholeNumberValue, last.first!.isASCII { code = digitCodesAll[d] }
    else if let c = named[last] { code = c }
    else { return nil }
    return HotKey(code: UInt32(code), mods: mods)
}

/// «top-inner-left» for Place.topInnerLeft: the raw value, words joined by «-».
func placeName(_ p: Place) -> String {
    p.rawValue.reduce(into: "") { s, c in if c.isUppercase { s += "-" + c.lowercased() } else { s.append(c) } }
}

private let keepNames: [(String, Keep)] = [("1-day", .day1), ("7-days", .days7), ("30-days", .days30), ("1-year", .year1), ("forever", .forever)]
private func keepName(_ k: Keep) -> String { keepNames.first { $0.1 == k }?.0 ?? k.rawValue }

/// The screen the panel opens on now: the one with the pointer.
private func screenNow() -> NSScreen? {
    let m = NSEvent.mouseLocation
    return NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main
}

private func ids(_ a: [String]) -> [Int64] { a.compactMap { Int64($0) } }

// Reads only an existing history: Store(dir:) makes the folders and an empty database, which a typo in --data or a Mac
// where Copia never ran must not get from a read (2026-11-24 review).
private func openCliStore(_ dir: URL) -> Store {
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("copia.sqlite").path) else {
        cliFail("No Copia history in \(dir.path).")
    }
    do { return try Store(dir: dir) } catch { cliFail("Cannot open \(dir.path): \(error)") }
}

private func entryDict(_ e: Entry, dir: URL, full: Bool = false) -> [String: Any] {
    let fmt = ISO8601DateFormatter()
    var d: [String: Any] = [
        "id": e.id,
        "copied": fmt.string(from: e.copied),
        "kind": e.kind.rawValue,
        "title": e.title,
        "bytes": e.bytes,
        "count": e.count,
        "concealed": e.concealed,
    ]
    if let app = e.app { d["app"] = app }
    if let url = e.url { d["url"] = url }
    if e.width > 0 && e.height > 0 { d["width"] = e.width; d["height"] = e.height }
    if let thumb = e.thumb {
        d["path"] = thumb.hasPrefix("/") ? thumb : dir.appendingPathComponent(thumb).path
    }
    if full { d["text"] = e.text } else { d["preview"] = cleanOneLine(e.text.isEmpty ? e.title : e.text) }
    return d
}

@MainActor func runCopiaCLI(_ rawArgs: [String]) -> Bool {
    // Run through a symlink (~/.local/bin/copia-cli, Homebrew's), the main bundle is the symlink's folder, not the app:
    // Open at Login (SMAppService, which reads the main bundle) then saw another app's login item (measured
    // 2026-12-09: «on» for a test copy that has none). The real binary is started in this process's place instead.
    if Bundle.main.bundleURL.standardizedFileURL != copiaAppBundle.bundleURL.standardizedFileURL,
       let real = copiaAppBundle.executableURL?.path {
        let argv = rawArgs   // argv[0] stays «copia-cli»: a bare `copia-cli` prints the usage, never opens the window
        var c = argv.map { strdup($0) } + [nil]
        execv(real, &c)
    }
    let exe = copiaAppBundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String ?? "Copia"
    let named = URL(fileURLWithPath: rawArgs[0]).lastPathComponent != exe
    let (dataDir, rest) = stripDataFlag(Array(rawArgs.dropFirst()))

    let usage = """
    Usage: \(copiaCliName) COMMAND

    History
      list [N] [--kind K] [--include-concealed] [--json]   newest first (kinds: text, link, color, image, files, other)
      search [--] QUERY [--limit N] [--include-concealed] [--json]
      get ID [--include-concealed] [--json]
      copy ID... [--plain] [--include-concealed]           one write, in the order given
      paste ID... [--plain] [--include-concealed]          as Return: copied, then pasted into the app in front
      edit ID TEXT | revert ID                             a text changed in place; Revert to Original
      reveal ID                                            Show in Finder
      open ID [--with APP]                                 Open With (a link: Open in Browser)
      delete ID... | delete --all --yes                    into Recently Deleted (--all: Clear Clipboard History)
      deleted [--include-concealed] [--json]               Recently Deleted, with the days left
      restore ID... | restore --all                        Put Back
      erase ID... --yes | erase --all --yes                Delete Immediately

    Windows
      show | hide                  the history panel (Show History key)
      window [PANE] | close-window the Copia window: all, text, links, images, video, audio, files, colors, deleted, settings
      queue [open|close]           the Paste Queue (toggles without a word)

    Settings (without a value: the current one)
      key show|queue|paste|copy|delete|preview [KEY]   e.g. opt+cmd+c, ctrl+opt+c, return, cmd+delete, cmd+y
      key plain [shift|command|option|control|fn]      the modifier added to Paste for Paste as Plain Text
      key pick [command|option|control]                Quick Pick's modifier (with 1-9)
      position [PLACE]             on the screen with the pointer: top-left, top-inner-left, top, top-inner-right,
                                   top-right, middle-left … middle … middle-right, bottom-left … bottom … bottom-right
      order [oldest|newest]        Paste Order (oldest: the order of copying)
      keep [1-day|7-days|30-days|1-year|forever] [--yes]   Keep History (--yes when older items would go)
      login [on|off]               Open at Login
      allow-paste                  Paste into Apps: asks macOS (System Settings › Privacy & Security › Accessibility)

    App
      status [--json] | start | stop | update | --version | --help

    --data DIR before or after a command: another history folder.
    """

    let guiFlags: Set<String> = [
        "--login", "--background", "--open-at-login", "--paste-to", "--data", "--quit-after",
        "--display", "--show", "--browser", "--queue", "--trial", "--appearance",
    ]

    guard let cmd = rest.first else {
        if named { print(usage); exit(0) }
        return false
    }

    switch cmd {
    case "--help", "-h":
        print(usage); exit(0)
    case "--version", "-V":
        let v = copiaAppBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let n = copiaAppBundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Copia"
        print("\(n) \(v)"); exit(0)
    case "list", "search", "get", "copy", "status", "paste", "edit", "revert", "reveal", "open", "delete", "deleted", "restore",
         "erase", "show", "hide", "window", "close-window", "queue", "key", "position", "order", "keep", "login", "allow-paste",
         "start", "stop", "update":
        break
    default:
        // macOS passes the app only flags: a word is a mistyped command, also through the app's full path.
        if named || !cmd.hasPrefix("-") || (cmd.hasPrefix("--") && !guiFlags.contains(cmd)) { cliFail(usage) }
        return false
    }

    if copiaAnswersForItself() {
        cliFail("\(copiaCliName) runs from a terminal or script, not launched as an app or launchd job.")
    }

    let tail = Array(rest.dropFirst())
    let misuse = "Wrong arguments for \(cmd): see \(copiaCliName) --help."
    switch cmd {
    case "status":
        let json = tail == ["--json"]
        guard tail.isEmpty || json else { cliFail(misuse) }
        let version = copiaAppBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let running = cliRunning()
        let dbPath = dataDir.appendingPathComponent("copia.sqlite").path
        let exists = FileManager.default.fileExists(atPath: dbPath)
        var d: [(String, Any)] = [("version", version), ("running", running), ("dataDir", dataDir.path), ("databaseExists", exists)]
        if exists {
            d.append(("databaseDamaged", Store.isDamaged(in: dataDir)))
            let s = openCliStore(dataDir)
            let k = s.keys, time = ISO8601DateFormatter()
            d.append(("databaseCopied", s.copied.map(time.string) ?? "never"))
            if let m = s.setting("mended").flatMap(Double.init) { d.append(("databaseMended", time.string(from: Date(timeIntervalSince1970: m)))) }
            d += [("entries", s.count(deleted: false)), ("recentlyDeleted", s.count(deleted: true)),
                  ("keep", s.keep.rawValue), ("keepHistory", keepName(s.keep)),
                  ("showHistoryKey", s.hotKey.text), ("pasteQueueKey", s.queueKey.text),
                  ("pasteOrder", s.newestFirst ? "newest" : "oldest"),
                  ("position", screenNow().map { placeName(s.setting("place." + screenKey($0)).flatMap(Place.init) ?? .standard) } ?? placeName(.standard)),
                  ("pasteKey", k.paste.text), ("pastePlainKey", k.plainText), ("plainModifier", k.plain.rawValue),
                  ("copyKey", k.copy.text), ("deleteKey", k.delete.text), ("previewKey", k.preview.text),
                  ("quickPick", k.pickText), ("pickModifier", k.pick.rawValue),
                  ("keyClashes", keyClashes(show: s.hotKey, queue: s.queueKey, keys: k))]
        }
        d.append(("openAtLogin", ["off", "on", "requiresApproval", "notFound"][min(loginItem.status.rawValue, 3)]))
        // What only the running app knows: its own Accessibility grant and the queue.
        if running, let r = askApp(["state"], dir: dataDir, timeout: 3) {
            for line in r.split(separator: "\n") {
                let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { d.append((kv[0], Int(kv[1]).map { $0 as Any } ?? kv[1])) }
            }
        }
        if json { cliJSON(Dictionary(d, uniquingKeysWith: { a, _ in a })) }
        for (k, v) in d {
            if let a = v as? [String] { print("\(k): \(a.isEmpty ? "none" : a.joined(separator: " "))") }
            else if let b = v as? Bool { print("\(k): \(b ? "yes" : "no")") }
            else { print("\(k): \(v)") }
        }
        exit(0)

    case "start":
        guard tail.isEmpty else { cliFail(misuse) }
        if cliRunning() { print("Copia is running."); exit(0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // Another history folder (--data) goes to the app too: started without it, it would open the default one.
        let standard = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/copia").path
        p.arguments = ["-g", copiaAppBundle.bundlePath, "--args", "--background"] + (dataDir.path == standard ? [] : ["--data", dataDir.path])
        try? p.run(); p.waitUntilExit()
        let end = Date().addingTimeInterval(10)
        while !cliRunning() && Date() < end { usleep(100_000) }
        guard cliRunning() else { cliFail("Copia did not start.") }
        print("Copia is running."); exit(0)

    case "stop":
        guard tail.isEmpty else { cliFail(misuse) }
        guard cliRunning() else { print("Copia is not running."); exit(0) }
        _ = needApp(["quit"], dir: dataDir)
        let end = Date().addingTimeInterval(10)
        while cliRunning() && Date() < end { usleep(100_000) }
        guard !cliRunning() else { cliFail("Copia did not quit.") }
        print("Copia quit."); exit(0)

    case "update":
        guard tail.isEmpty else { cliFail(misuse) }
        _ = needApp(["update"], dir: dataDir)
        print("Checking for updates: Copia shows what it finds."); exit(0)

    case "show", "hide", "close-window":
        guard tail.isEmpty else { cliFail(misuse) }
        _ = needApp([cmd], dir: dataDir); exit(0)

    case "window":
        guard tail.count <= 1 else { cliFail(misuse) }
        if let p = tail.first, Pane(rawValue: p) == nil { cliFail("No pane \(p): \(Pane.allCases.map(\.rawValue).joined(separator: ", ")).") }
        _ = needApp(["window"] + tail, dir: dataDir); exit(0)

    case "queue":
        guard tail.count <= 1, tail.allSatisfy({ ["open", "close"].contains($0) }) else { cliFail(misuse) }
        print("Paste Queue: " + needApp(["queue"] + tail, dir: dataDir)); exit(0)

    case "allow-paste":
        guard tail.isEmpty else { cliFail(misuse) }
        let r = needApp(["allow-paste"], dir: dataDir)
        print(r == "on" ? "Paste into Apps: on." : "Paste into Apps: macOS asks now (System Settings › Privacy & Security › Accessibility)."); exit(0)

    case "login":
        guard tail.count <= 1 else { cliFail(misuse) }
        let names = ["off", "on", "requiresApproval", "notFound"]
        if let v = tail.first {
            guard v == "on" || v == "off" else { cliFail(misuse) }
            // Already so: nothing to do, and unregistering what is not there is an error to macOS.
            do {
                if v == "on" { if loginItem.status != .enabled { try loginItem.register() } }
                else if loginItem.status == .enabled || loginItem.status == .requiresApproval { try loginItem.unregister() }
            }
            catch { cliFail("Open at Login: \(error.localizedDescription)") }
            if v == "on" && loginItem.status == .requiresApproval {
                cliFail("Open at Login waits for approval in System Settings › General › Login Items.")
            }
        }
        print("Open at Login: " + names[min(loginItem.status.rawValue, 3)]); exit(0)

    case "key":
        guard let which = tail.first, tail.count <= 2 else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        var k = s.keys
        let value = tail.count == 2 ? tail[1] : nil
        switch which {
        case "show", "queue":
            if let value {
                guard let h = parseKey(value) else { cliFail("Not a key: \(value).") }
                // As the window's recorder takes a global key (HotKey.from): ⌘, ⌥ or ⌃, and never ⌘ alone.
                guard h.mods & UInt32(cmdKey | optionKey | controlKey) != 0, h.mods != UInt32(cmdKey) else {
                    cliFail("A global key needs ⌥ or ⌃ (⌘ alone would take an app's own command).")
                }
                if which == "show" { s.hotKey = h } else { s.queueKey = h }
            }
            print((which == "show" ? s.hotKey : s.queueKey).text)
        case "paste", "copy", "delete", "preview":
            let path: WritableKeyPath<Keys, HotKey> = which == "paste" ? \.paste : which == "copy" ? \.copy : which == "delete" ? \.delete : \.preview
            if let value {
                guard let h = parseKey(value), h.code != UInt32(kVK_Escape) else { cliFail("Not a key here: \(value) (Esc is kept for closing).") }
                k[keyPath: path] = h; s.keys = k
            }
            print(s.keys[keyPath: path].text)
        case "plain":
            if let value { guard let m = PlainMod(rawValue: value) else { cliFail(misuse) }; k.plain = m; s.keys = k }
            print("\(s.keys.plain.rawValue) (\(s.keys.plainText))")
        case "pick":
            if let value { guard let m = PickMod(rawValue: value) else { cliFail(misuse) }; k.pick = m; s.keys = k }
            print("\(s.keys.pick.rawValue) (\(s.keys.pickText))")
        default: cliFail(misuse)
        }
        if value != nil {
            appReload(dataDir)
            // The window shows these in red under the keys; here they go to stderr, and the setting stays as given.
            for c in keyClashes(show: s.hotKey, queue: s.queueKey, keys: s.keys) { FileHandle.standardError.write(Data((c + "\n").utf8)) }
        }
        exit(0)

    case "position":
        guard tail.count <= 1 else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        guard let screen = screenNow() else { cliFail("No screen.") }
        if let v = tail.first {
            guard let p = Place.allCases.first(where: { placeName($0) == v }) else {
                cliFail("No place \(v): \(Place.allCases.map(placeName).joined(separator: ", ")).")
            }
            s.setSetting("place." + screenKey(screen), p.rawValue)
            appReload(dataDir)
        }
        print(placeName(s.setting("place." + screenKey(screen)).flatMap(Place.init) ?? .standard)); exit(0)

    case "order":
        guard tail.count <= 1 else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        if let v = tail.first { guard v == "oldest" || v == "newest" else { cliFail(misuse) }; s.newestFirst = v == "newest"; appReload(dataDir) }
        print(s.newestFirst ? "newest" : "oldest"); exit(0)

    case "keep":
        let yes = tail.contains("--yes")
        let rest = tail.filter { $0 != "--yes" }
        guard rest.count <= 1 else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        if let v = rest.first {
            guard let k = keepNames.first(where: { $0.0 == v })?.1 else { cliFail(misuse) }
            // This Store does not look for damage itself: untold, it would delete the pictures and long texts whose rows cannot be read.
            if Store.isDamaged(in: dataDir) {
                if k.seconds != nil { cliFail("The history file is damaged: nothing is cleaned out of it.") }
                s.setDamaged()
            }
            // The window asks «Delete N objects immediately?» when a shorter period would remove older copies.
            let n = s.olderThan(k)
            if n > 0 && !yes { cliFail("\(n) older \(n == 1 ? "item" : "items") would be deleted immediately: add --yes.") }
            s.keep = k
            guard s.keep == k else { cliFail("Nothing was changed: the history could not be written.") }
            s.eraseOlder(than: k)
            s.cleanFiles()
            if !cliRunning() { Store.dropHalves(in: dataDir) }   // as erase does
            appReload(dataDir)
        }
        print(keepName(s.keep)); exit(0)

    case "deleted":
        let json = tail.contains("--json"), includeConcealed = tail.contains("--include-concealed")
        guard tail.allSatisfy({ ["--json", "--include-concealed"].contains($0) }) else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        let every = s.entries(deleted: true)
        let items = every.filter { includeConcealed || !$0.concealed }
        // `restore --all` and `erase --all` take these too.
        if items.count < every.count { FileHandle.standardError.write(Data("\(every.count - items.count) concealed not shown (--include-concealed).\n".utf8)) }
        if json { cliJSON(items.map { e -> [String: Any] in var d = entryDict(e, dir: dataDir); d["daysLeft"] = daysLeftCount(e, days: s.deletedDays(e)); return d }) }
        for e in items { print("\(e.id)\t\(daysLeftCount(e, days: s.deletedDays(e)))d\t\(e.kind.rawValue)\t\(cleanOneLine(e.text.isEmpty ? e.title : e.text))") }
        exit(0)

    case "delete", "restore", "erase":
        let all = tail.contains("--all"), yes = tail.contains("--yes")
        let given = ids(tail.filter { !$0.hasPrefix("--") })
        guard tail.allSatisfy({ $0.hasPrefix("--") ? ["--all", "--yes"].contains($0) : Int64($0) != nil }),
              all == given.isEmpty else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        let deleted = cmd != "delete"
        let pool = Set(s.entries(deleted: deleted).map(\.id))
        let target = all ? Array(pool) : given
        for id in target where !pool.contains(id) {
            cliFail(s.entry(id) == nil ? "No entry with id \(id)." : deleted ? "Entry \(id) is not in Recently Deleted." : "Entry \(id) is in Recently Deleted already.")
        }
        // The window asks before Clear Clipboard History and before Delete Immediately.
        if (cmd == "erase" || (cmd == "delete" && all)) && !yes { cliFail("Add --yes: \(cmd == "erase" ? "this can’t be undone" : "everything copied moves to Recently Deleted").") }
        let ok = cmd == "delete" ? s.delete(target) : cmd == "restore" ? s.undelete(target) : s.erase(target)
        guard ok else { cliFail("Nothing was changed: the history could not be written.") }
        if cmd == "erase", !cliRunning() { Store.dropHalves(in: dataDir) }   // of a copy a Copia that crashed was writing
        appReload(dataDir)
        let verb = cmd == "delete" ? "Moved to Recently Deleted" : cmd == "restore" ? "Put back" : "Deleted immediately"
        print("\(verb): \(target.count) \(target.count == 1 ? "entry" : "entries")."); exit(0)

    case "edit":
        guard tail.count == 2, let id = Int64(tail[0]) else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
        guard e.kind == .text else { cliFail("Entry \(id) is not a text (only texts are edited in place).") }
        if e.concealed { cliFail("Entry \(id) is concealed.") }
        guard s.edit(id, plain: tail[1], rtf: nil) else { cliFail("Nothing was changed: the history could not be written.") }
        appReload(dataDir)
        print("Edited \(id)."); exit(0)

    case "revert":
        guard tail.count == 1, let id = Int64(tail[0]) else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        guard s.entry(id) != nil else { cliFail("No entry with id \(id).") }
        guard s.hasOriginal(id) else { cliFail("Entry \(id) was never edited.") }
        guard s.revert(id) else { cliFail("Nothing was changed: the history could not be written.") }
        appReload(dataDir)
        print("Reverted \(id)."); exit(0)

    case "reveal":
        guard tail.count == 1, let id = Int64(tail[0]) else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
        let urls = entryFiles(e, store: s).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard e.kind == .files, !urls.isEmpty else { cliFail("Entry \(id) has no file to show.") }
        NSWorkspace.shared.activateFileViewerSelecting(urls); exit(0)

    case "open":
        guard let first = tail.first, let id = Int64(first) else { cliFail(misuse) }
        var app: URL? = nil
        if tail.count == 3, tail[1] == "--with" {
            let w = tail[2]
            app = w.hasSuffix(".app") || w.hasPrefix("/") ? URL(fileURLWithPath: w)
                : NSWorkspace.shared.urlForApplication(withBundleIdentifier: w)
                    ?? ["/Applications", "/System/Applications"].map { URL(fileURLWithPath: "\($0)/\(w).app") }.first { FileManager.default.fileExists(atPath: $0.path) }
            guard let a = app, FileManager.default.fileExists(atPath: a.path) else { cliFail("No app \(w).") }
        } else if tail.count != 1 { cliFail(misuse) }
        let s = openCliStore(dataDir)
        guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
        if e.concealed { cliFail("Entry \(id) is concealed.") }
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        let cfg = NSWorkspace.OpenConfiguration()
        if e.kind == .link, app == nil, let u = URL(string: e.address), u.scheme != nil {
            NSWorkspace.shared.open(u, configuration: cfg) { _, err in failure = err; done.signal() }
        } else {
            let urls = entryFiles(e, store: s, forOpening: true, toEdit: true)
            guard !urls.isEmpty else { cliFail("Entry \(id) has nothing to open.") }
            if let app { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: cfg) { _, err in failure = err; done.signal() } }
            else { NSWorkspace.shared.open(urls, withApplicationAt: NSWorkspace.shared.urlForApplication(toOpen: urls[0]) ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: cfg) { _, err in failure = err; done.signal() } }
        }
        _ = done.wait(timeout: .now() + 10)
        if let failure { cliFail("Cannot open: \(failure.localizedDescription)") }
        exit(0)

    case "paste":
        var plain = false, includeConcealed = false, list: [Int64] = []
        for a in tail {
            switch a {
            case "--plain": plain = true
            case "--include-concealed": includeConcealed = true
            default: guard let id = Int64(a) else { cliFail(misuse) }; list.append(id)
            }
        }
        guard !list.isEmpty else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        for id in list {
            guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
            if e.concealed && !includeConcealed { cliFail("Entry \(id) is concealed (pass --include-concealed to paste it).") }
        }
        _ = needApp(["paste"] + list.map(String.init) + (plain ? ["--plain"] : []), dir: dataDir)
        print("Pasted \(list.count) \(list.count == 1 ? "entry" : "entries")."); exit(0)

    case "list":
        var limit = 20, kind: Kind? = nil, includeConcealed = false, json = false
        var i = 0
        while i < tail.count {
            switch tail[i] {
            case "--json": json = true; i += 1
            case "--include-concealed": includeConcealed = true; i += 1
            case "--kind":
                guard i + 1 < tail.count, let k = Kind(rawValue: tail[i + 1]) else { cliFail(misuse) }
                kind = k; i += 2
            default:
                guard let n = Int(tail[i]), n > 0 else { cliFail(misuse) }
                limit = n; i += 1
            }
        }
        let s = openCliStore(dataDir)
        var items = s.entries(deleted: false)
        if !includeConcealed { items = items.filter { !$0.concealed } }
        if let kind { items = items.filter { $0.kind == kind } }
        let slice = Array(items.prefix(limit))
        if json { cliJSON(slice.map { entryDict($0, dir: dataDir) }) }
        let fmt = ISO8601DateFormatter()
        for e in slice {
            print("\(e.id)\t\(fmt.string(from: e.copied))\t\(e.kind.rawValue)\t\(cleanOneLine(e.text.isEmpty ? e.title : e.text))")
        }
        exit(0)

    case "search":
        // «--» first: what follows is the text, dashes and all.
        let start = tail.first == "--" ? 1 : 0
        guard start < tail.count, start == 1 || !tail[0].hasPrefix("--") else { cliFail(misuse) }
        let query = tail[start]
        var limit = 20, includeConcealed = false, json = false
        var i = start + 1
        while i < tail.count {
            switch tail[i] {
            case "--json": json = true; i += 1
            case "--include-concealed": includeConcealed = true; i += 1
            case "--limit":
                guard i + 1 < tail.count, let n = Int(tail[i + 1]), n > 0 else { cliFail(misuse) }
                limit = n; i += 2
            default: cliFail(misuse)
            }
        }
        let s = openCliStore(dataDir)
        let (hit, byPicture) = s.searchWithPictures(query)
        let matches = s.entries(deleted: false).filter { e in
            if !includeConcealed && e.concealed { return false }
            return hit.contains(e.id)
        }
        let slice = Array(matches.prefix(limit))
        // Found by the text in its pictures: the line that holds the query, as the panel's row shows it.
        var found: [Int64: String] = [:]
        for e in slice where byPicture.contains(e.id) { found[e.id] = s.pictureText(e.id).flatMap { foundLine($0, query)?.text } }
        if json {
            cliJSON(slice.map { e in
                var d = entryDict(e, dir: dataDir)
                if let f = found[e.id] { d["found"] = f }
                return d
            })
        }
        let fmt = ISO8601DateFormatter()
        for e in slice {
            print("\(e.id)\t\(fmt.string(from: e.copied))\t\(e.kind.rawValue)\t\(cleanOneLine(found[e.id] ?? (e.text.isEmpty ? e.title : e.text)))")
        }
        exit(0)

    case "get":
        guard let idStr = tail.first, let id = Int64(idStr) else { cliFail(misuse) }
        var includeConcealed = false, json = false
        for flag in tail.dropFirst() {
            switch flag {
            case "--json": json = true
            case "--include-concealed": includeConcealed = true
            default: cliFail(misuse)
            }
        }
        let s = openCliStore(dataDir)
        guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
        if e.concealed && !includeConcealed { cliFail("Entry \(id) is concealed (pass --include-concealed to read it).") }
        if json {
            var d = entryDict(e, dir: dataDir, full: true)
            if let t = s.pictureText(id), !t.isEmpty { d["pictureText"] = t }
            if e.kind == .files { d["paths"] = entryFiles(e, store: s).map(\.path) }
            cliJSON(d)
        }
        if e.kind == .image, let thumb = e.thumb {
            print(dataDir.appendingPathComponent(thumb).path)
        } else {
            print(shownText(e.text.isEmpty ? e.title : e.text))
        }
        exit(0)

    case "copy":
        var ids: [Int64] = [], plain = false, includeConcealed = false
        for a in tail {
            switch a {
            case "--plain": plain = true
            case "--include-concealed": includeConcealed = true
            default:
                guard let id = Int64(a) else { cliFail(misuse) }
                ids.append(id)
            }
        }
        guard !ids.isEmpty else { cliFail(misuse) }
        let s = openCliStore(dataDir)
        var sel: [(Entry, [[Rep]])] = []
        for id in ids {
            guard let e = s.entry(id) else { cliFail("No entry with id \(id).") }
            if e.concealed && !includeConcealed { cliFail("Entry \(id) is concealed (pass --include-concealed to copy it).") }
            sel.append((e, s.reps(id)))
        }
        if !plain, Copia.gone(sel.map(\.0), store: s) { cliFail("The file is not there any more.") }
        if plain {
            let text = Copia.plainText(sel.map(\.0), store: s)
            guard !text.isEmpty else { cliFail("No plain text to copy.") }
            Copia.writePlain(text, concealed: sel.contains { $0.0.concealed })
        } else {
            Copia.write(sel, store: s)
            TIFFProvider.keepPromises()
        }
        s.touch(ids)
        // As a copy made in a window: the lists show it on top, and an open queue takes it.
        // Only of the usual folder: the app that runs on another would not answer (--data).
        if cliRunning(), dataDir.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/copia").path { _ = askApp(["copied"] + ids.map(String.init) + (plain ? ["--plain"] : []), dir: dataDir) }
        print("Copied \(ids.count) \(ids.count == 1 ? "entry" : "entries").")
        exit(0)

    default:
        cliFail(misuse)
    }
}
