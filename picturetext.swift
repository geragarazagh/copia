// Text in copied pictures, found by the ordinary search (his yes 2026-12-13, «если это не сильно нагружает систему»;
// wanted since 2026-11-15 as «later, if cheap»).
//
// - Each picture is read once, on this Mac, by Vision with Pixlift's recognition (ocr.swift), and the text is kept with
//   its entry (table picture_text, store.swift); a search reads the stored text and never a picture. Nothing leaves the
//   Mac, and no permission is asked: only picture bytes Copia already holds are read, never a file of the person's.
// - Reading happens in a process of its own, `Copia --read-pictures`, started for a run of pictures and gone 30 s after
//   the last one, so Vision's models never stay in Copia's memory; it runs at the background priority macOS gives its
//   own indexing (PRIO_DARWIN_BG: efficiency cores, throttled disk and GPU), one picture at a time; a request that
//   stalls (Vision has, once in ~3 000 in Pixlift) ends with the process.
// - A new copy is read at once. Pictures kept before this version are read only while the Mac is on its power adapter,
//   not in Low Power Mode, not hot, and nobody has touched it for a minute, as Photos analyses a library; the moment the
//   person is back the reading waits again.
// - A match in a picture's text is shown the way Apple shows a found word (Notes', Mail's and Safari's find): the line
//   of the picture that holds it stands in the row in place of «Image», the word on the system's find highlight. A text
//   is shown the same way: its title when the word is in it, else the line further down that holds it.
import AppKit
import IOKit.ps

// MARK: the reading process (`Copia --read-pictures`)

/// One request: a little-endian UInt32 length, then the picture's bytes (any format ImageIO reads). One answer: the
/// same length word, then the text as UTF-8 (none for a picture ImageIO cannot read or too small to hold a letter);
/// `failedReply` as the length means Vision failed on it.
let failedReply: UInt32 = 0xFFFF_FFFF

/// The longest side a picture is read at. Bigger ones are shrunk first (by ImageIO, so a 20 000 px picture never sits
/// whole in memory); a 6K display's full screen still goes in at its own size.
let pictureMaxSide = 6400

enum PictureReader {
    /// Serves requests from stdin until it closes. With `check`, first reads two cards of known text (Pixlift's
    /// self-test) and rebuilds Vision's model cache when they come out wrong: a bad compile makes every later request
    /// silently drop whole lines, which here would hide pictures from the search for good.
    static func serve(check: Bool) -> Never {
        // The whole process at background priority: the scheduler keeps it on the efficiency cores and throttles its disk.
        setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG)
        signal(SIGPIPE, SIG_IGN)
        // Gone with Copia, whichever way it ends (quit, update, crash): without this the process finished the picture or
        // the self-test in hand first, minutes at times, as an orphan beside a Copia started again.
        let parent = getppid()
        if parent == 1 { _exit(0) }
        parentWatch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
        parentWatch?.setEventHandler { _exit(0) }
        parentWatch?.resume()
        if getppid() != parent { _exit(0) }   // ended before the watch was set
        visionLimit = 300   // the first request may compile the models (30 s and more)
        if check { _ = runAsync { await Self.check() } }
        let input = FileHandle.standardInput, output = FileHandle.standardOutput
        while true { autoreleasepool { serveOne(input, output) } }
    }

    nonisolated(unsafe) private static var parentWatch: DispatchSourceProcess?   // set once, before any request

    /// One request and its answer, in a pool of its own and with Core Image's caches emptied after it: without both,
    /// a burst of 50 screenshots grew the process to 528 MB (measured, copia-tests pictureburst).
    private static func serveOne(_ input: FileHandle, _ output: FileHandle) {
        guard let n = readWord(input) else { exit(0) }
        let bytes = n > 0 ? input.readData(ofLength: Int(n)) : Data()
        guard bytes.count == Int(n) else { exit(0) }
        // A picture ImageIO cannot read, or one too small to hold a letter (a tracking pixel, a divider), has no text:
        // an empty answer, so the other pictures of its copy are kept. Only Vision's own failure is a failure.
        let text: String?
        if let img = decode(bytes) { text = runAsync { try? await pictureText(img) } ?? nil } else { text = "" }
        ciContext.clearCaches()
        if text != nil { visionLimit = 30 }
        var reply = Data()
        if let text {
            let d = Data(text.utf8)
            reply.append(word(UInt32(d.count))); reply.append(d)
        } else {
            reply.append(word(failedReply))
        }
        do { try output.write(contentsOf: reply) } catch { exit(0) }
    }

    static func check() async {
        for _ in 1...3 {
            guard await selfTest() != nil else { return }
            try? FileManager.default.removeItem(at: modelCache())
        }
    }

    static func decode(_ d: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = p?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard w >= 8, h >= 8 else { return nil }
        // A picture with an orientation goes in as stored: Vision turns it itself (measured 2026-12-14: on its side on
        // 13.7.4 and 27.2, upside down on 27.2, read whole).
        if max(w, h) <= pictureMaxSide {
            return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pictureMaxSide, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Waits for async work on this (non-main, run-loop-less) thread.
    static func runAsync<T>(_ work: @escaping @Sendable () async -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached { box.value = await work(); done.signal() }
        done.wait()
        return box.value
    }

    final class Box<T>: @unchecked Sendable { var value: T? }   // written once before the semaphore, read after it
}

func word(_ n: UInt32) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }

func readWord(_ h: FileHandle) -> UInt32? {
    let d = h.readData(ofLength: 4)
    guard d.count == 4 else { return nil }
    return d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
}

// MARK: the app's side: what to read, when, and the process that reads it

/// A request to the reading process from the app: runs on one serial queue of its own, never on the main thread.
final class PictureProcess: @unchecked Sendable {   // used only on PictureText's serial `work` queue
    private var process: Process?
    private var toChild: FileHandle?, fromChild: FileHandle?
    let executable: URL

    init(executable: URL) { self.executable = executable }

    static let maxReply: UInt32 = 4 << 20

    var running: Bool { process?.isRunning == true }
    /// A process started with the self-test has answered, so the self-test ran to its end (read and reset by
    /// PictureText on its queue).
    var checked = false
    private var checking = false
    /// The running process's pid, read from any thread (the tests sample it from the main one).
    var pid: Int32? { pidLock.lock(); defer { pidLock.unlock() }; return shownPID }
    private let pidLock = NSLock()
    private var shownPID: Int32?
    private func setPID(_ p: Int32?) { pidLock.lock(); shownPID = p; pidLock.unlock() }

    /// The text of one picture, "" when it holds none, nil when it could not be read (the process is then ended, so a
    /// second try runs in a new one). `timeout` holds for the whole request, the picture's writing included: a process
    /// that stops reading (stuck at its start, or in the self-test) would otherwise hold the queue for ever once a
    /// picture outgrows the pipe's 64 KB. `check`: a process started for it reads the self-test cards first
    /// (PictureReader.check), which on a fresh model cache takes minutes (86 s measured, background priority, a loaded
    /// Mac), so that request gets `checkTimeout` instead.
    func read(_ picture: Data, timeout: TimeInterval, check: Bool = false, checkTimeout: TimeInterval = 0) -> String? {
        var limit = timeout
        if !running { start(check: check); if check { limit = max(timeout, checkTimeout); checking = true } }
        guard let toChild, let fromChild else { return nil }
        // The length goes as 4 bytes: a picture of 4 GB or more would trap here and take Copia down at every start
        // (security pass 2026-12-14). Such a picture counts as one with no text.
        guard let count = UInt32(exactly: picture.count) else { return "" }
        let end = Date().addingTimeInterval(limit)
        var frame = word(count); frame.append(picture)
        guard writeAll(toChild, frame, until: end) else { stop(); return nil }
        guard let n = readWord(fromChild, until: end) else { stop(); return nil }
        if checking { checking = false; checked = true }   // any answer: the self-test before it is done
        if n == failedReply { stop(); return nil }
        // A picture's text is kilobytes; a length past this is not an answer of the reader (found with /usr/bin/yes
        // standing in for a stalled one: its «y\ny\n» read as 175 MB, and it pours that out within the limit).
        guard n <= Self.maxReply else { stop(); return nil }
        guard let body = readExactly(fromChild, Int(n), until: end) else { stop(); return nil }
        return String(decoding: body, as: UTF8.self)
    }

    private func start(check: Bool) {
        let p = Process()
        p.executableURL = executable
        p.arguments = ["--read-pictures"] + (check ? ["--check"] : [])
        // Nothing of the app's environment is needed (trial switches, DYLD_*); HOME finds the model cache.
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        // Writing into the pipe of a process that has ended raises SIGPIPE, which ends Copia itself (AppKit leaves it at
        // its default): the write gets EPIPE instead. Non-blocking, so a write never waits past the request's limit.
        let w = i.fileHandleForWriting.fileDescriptor
        _ = fcntl(w, F_SETNOSIGPIPE, 1)
        _ = fcntl(w, F_SETFL, fcntl(w, F_GETFL) | O_NONBLOCK)
        do { try p.run() } catch { return }
        process = p; toChild = i.fileHandleForWriting; fromChild = o.fileHandleForReading
        setPID(p.processIdentifier)
    }

    /// Closing its input ends the process by itself; one that does not go in 2 s is killed.
    func stop() {
        guard let p = process else { return }
        try? toChild?.close()
        let deadline = Date().addingTimeInterval(2)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL); p.waitUntilExit() }
        try? fromChild?.close()
        process = nil; toChild = nil; fromChild = nil
        checking = false
        setPID(nil)
    }

    private func readWord(_ h: FileHandle, until end: Date) -> UInt32? {
        guard let d = readExactly(h, 4, until: end) else { return nil }
        return d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    /// Waits until `fd` is ready for `events` or `end` passes.
    private func ready(_ fd: Int32, _ events: Int32, until end: Date) -> Bool {
        while true {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { return false }
            var p = pollfd(fd: fd, events: Int16(events), revents: 0)
            let r = poll(&p, 1, Int32(min(left, 3600) * 1000))
            if r < 0 && errno == EINTR { continue }
            return r > 0
        }
    }

    private func writeAll(_ h: FileHandle, _ data: Data, until end: Date) -> Bool {
        let fd = h.fileDescriptor
        return data.withUnsafeBytes { (all: UnsafeRawBufferPointer) -> Bool in
            guard let base = all.baseAddress else { return true }   // nothing to write
            var sent = 0
            while sent < all.count {
                let n = Darwin.write(fd, base + sent, all.count - sent)
                if n > 0 { sent += n; continue }
                guard n < 0, errno == EAGAIN || errno == EINTR else { return false }   // EPIPE: the process is gone
                guard ready(fd, POLLOUT, until: end) else { return false }
            }
            return true
        }
    }

    private func readExactly(_ h: FileHandle, _ n: Int, until end: Date) -> Data? {
        var out = Data()
        let fd = h.fileDescriptor
        var buf = [UInt8](repeating: 0, count: 65536)
        while out.count < n {
            guard ready(fd, POLLIN, until: end) else { return nil }
            let got = Darwin.read(fd, &buf, min(buf.count, n - out.count))
            guard got > 0 else { return nil }
            out.append(contentsOf: buf[0..<got])
        }
        return out
    }
}

/// Reads the pictures of entries for the app, one at a time; everything here runs on the main thread but the reading.
final class PictureText {
    static let shared = PictureText()
    /// Set by the app; until then nothing is read.
    var store: Store?
    /// An entry's text came: a search on screen is run again so it can show up.
    var found: ((Int64) -> Void)?
    /// The binary that serves `--read-pictures` (the app's own; the tests point it at a built Copia).
    var executable = Bundle.main.executableURL
    /// The person is away from the Mac and it may work on old pictures (tests replace it).
    var mayReadOld: () -> Bool = { quietMac() }

    /// The most pictures read in one entry: a copy of 50 pictures takes a few minutes on the efficiency cores; the rest
    /// of a larger one stays unsearched rather than hold the queue.
    static let maxPerEntry = 50
    /// One picture's limit, its first request with the models' compile included: Vision has stalled for good.
    static var timeout: TimeInterval = 120
    /// The limit of the first picture of a process that runs the self-test first: a fresh compile and the self-test's
    /// own rebuilds of the cache (up to three) come before it.
    static var checkTimeout: TimeInterval = 480
    /// The reading process stays this long after the last picture, so a run of copies starts it once.
    static var linger: TimeInterval = 30

    private var fresh: [Int64] = []          // new copies waiting, the newest last
    private var busy = false
    private var failures: [Int64: Int] = [:]
    private var skipped = Set<Int64>()
    private var lastUse = Date.distantPast
    private var oldTimer: Timer?
    private let work = DispatchQueue(label: "com.geragaraza.copia.picturetext", qos: .utility)
    private var reader: PictureProcess?
    /// Pictures read in this run of the app (the tests and copia-cli status count them).
    private(set) var readCount = 0

    func start(store: Store) {
        self.store = store
        failures = [:]; skipped = []   // entry ids are a store's own
        next()
    }

    /// A copy just kept: read at once when it holds pictures.
    func want(_ id: Int64, kind: Kind) {
        guard store != nil, kind == .image || kind == .files else { return }
        fresh.removeAll { $0 == id }
        fresh.append(id)
        next()
    }

    var idle: Bool { !busy && fresh.isEmpty }

    private func next() {
        guard !busy, let store else { return }
        var id: Int64?
        while id == nil, let f = fresh.popLast() { if store.needsPictureText(f) { id = f } }
        var fromHistory = false
        if id == nil, let old = store.picturesToRead(limit: 1, skipping: skipped).first { id = old; fromHistory = true }
        guard let id else { oldTimer?.invalidate(); oldTimer = nil; retireSoon(); return }
        // An entry with nothing to read (a Finder copy: its picture is the file's icon) is done without reading, at any
        // time: left for a quiet Mac, it kept the minute's check running on battery for good.
        guard let (digest, sources) = store.pictureSources(id), !sources.isEmpty else {
            // Not written (a full disk): left until the next start, or it comes up again at once, without end.
            if let digest = store.entry(id)?.digest, !store.setPictureText(id, digest: digest, text: "") { skipped.insert(id) }
            DispatchQueue.main.async { self.next() }
            return
        }
        if fromHistory && !mayReadOld() { waitForQuiet(); return }
        busy = true
        let dir = store.dir
        if let r = reader, r.executable != executable { reader = nil; work.async { r.stop() } }   // the tests swap it
        if reader == nil, let exe = executable { reader = PictureProcess(executable: exe) }
        // The self-test once per system and app version: Vision compiles its models anew after an update. Marked done
        // only once a process started with it has answered: one ended during it (its limit, a quit) runs it again.
        let stamp = pictureCheckStamp(), check = store.setting("pictures.checked") != stamp
        let reader = reader, timeout = Self.timeout, checkTimeout = Self.checkTimeout
        work.async {
            var texts: [String] = [], failed = false, gone = 0
            for r in sources.prefix(Self.maxPerEntry) {
                guard let bytes = r.data ?? r.file.flatMap({ try? Data(contentsOf: dir.appendingPathComponent($0)) }) else { gone += 1; continue }
                guard let t = reader?.read(bytes, timeout: timeout, check: check, checkTimeout: checkTimeout) else { failed = true; break }
                if !t.isEmpty { texts.append(t) }
            }
            if gone > 0 && texts.isEmpty { failed = true }   // its picture is missing: not «read, no text» for good
            let checked = reader?.checked == true
            reader?.checked = false
            let (read, broke) = (texts, failed)
            DispatchQueue.main.async { self.done(id, digest: digest, texts: read, failed: broke, checked: checked ? stamp : nil) }
        }
    }

    private func done(_ id: Int64, digest: String, texts: [String], failed: Bool, checked stamp: String?) {
        busy = false
        lastUse = Date()
        if let stamp { store?.setSetting("pictures.checked", stamp) }
        if failed {
            // Once more at once, in a new process; a second failure leaves the entry unread until the app starts again,
            // so one picture Vision cannot read never spins the queue.
            failures[id, default: 0] += 1
            if failures[id, default: 0] < 2 { fresh.append(id) } else { skipped.insert(id) }
        } else if let store {
            readCount += 1
            if !store.setPictureText(id, digest: digest, text: texts.joined(separator: "\n")) { skipped.insert(id) }
            if !texts.isEmpty { found?(id) }
        }
        next()
    }

    /// The reading process goes once nothing has come for `linger` seconds.
    private func retireSoon() {
        let stamp = lastUse
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger) { [weak self] in
            guard let self, !self.busy, self.lastUse == stamp, let r = self.reader else { return }
            self.reader = nil
            self.work.async { r.stop() }
        }
    }

    /// Entries put back from Recently Deleted may hold pictures not read yet: looked at as any old ones.
    func restored() { next() }

    /// Old pictures wait for a quiet Mac: looked at once a minute while any are left, never otherwise.
    private func waitForQuiet() {
        retireSoon()
        guard oldTimer == nil else { return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, !self.busy else { return }
            self.next()
        }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        oldTimer = t
    }

    /// The reading process's pid while it runs (tests).
    var readerPID: Int32? { reader?.pid }
}

/// Seconds since the person last touched a key, the trackpad or the mouse (the screen saver's own clock; no
/// permission needed).
func secondsIdle() -> Double {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard s != 0 else { return 0 }
    defer { IOObjectRelease(s) }
    guard let v = IORegistryEntryCreateCFProperty(s, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? NSNumber else { return 0 }
    return v.doubleValue / 1_000_000_000
}

/// On the power adapter (a Mac with no battery counts as on power).
func onPower() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
    return type == kIOPMACPowerKey
}

/// When old pictures may be read: on power, not in Low Power Mode, not hot, a minute untouched.
func quietMac() -> Bool {
    onPower() && !ProcessInfo.processInfo.isLowPowerModeEnabled
        && ProcessInfo.processInfo.thermalState.rawValue <= ProcessInfo.ThermalState.fair.rawValue && secondsIdle() >= 60
}

/// The system build and the app's version: Vision's models are compiled again after either changes.
func pictureCheckStamp() -> String {
    ProcessInfo.processInfo.operatingSystemVersionString + " " + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
}

/// Why there is no plain text in these picks: a picture copied a moment ago may still be waiting to be read.
func noTextNote(_ picked: [Entry], store: Store) -> String {
    picked.contains { $0.kind == .image && store.needsPictureText($0.id) } ? L("The text in this picture is not read yet") : L("No text")
}

// MARK: showing a match

/// The line of a picture's text that holds the query, cut so the match is in sight, with the match's range in it.
struct FoundLine: Equatable {
    var text: String
    var match: NSRange
}

/// How far into a line a match may start before the line is cut in front of it: a row shows about 60 characters, an
/// icon's name two lines of about 16.
let foundLead = 24, foundLeadShort = 8

func foundLine(_ text: String, _ rawQuery: String, lead: Int = foundLead) -> FoundLine? {
    let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    // One search over the whole text, then the line around the match (a line at a time was ~1 ms a picture).
    guard !q.isEmpty, let hit = text.range(of: q, options: opts) else { return nil }
    let lineRange = text.lineRange(for: hit)
    var s = String(text[lineRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let r = s.range(of: q, options: opts) else { return nil }
    var match = NSRange(r, in: s)
    if s.distance(from: s.startIndex, to: r.lowerBound) > lead {
        // Cut at a word start a few words before the match, so the words around it still read; never further back than
        // `lead` (a long word, an address, would carry the match out of sight), then inside the word.
        let near = s.index(r.lowerBound, offsetBy: -lead / 2), far = s.index(r.lowerBound, offsetBy: -lead)
        var cut = near
        while cut > far, !s[s.index(before: cut)].isWhitespace { cut = s.index(before: cut) }
        if cut == far && !s[s.index(before: cut)].isWhitespace { cut = near }
        let dropped = s[s.startIndex..<cut].utf16.count
        s = "…" + String(s[cut...])
        match.location += 1 - dropped   // «…» is one UTF-16 unit
    }
    // The shown line is at most 300 characters (a prefix): a longer match is highlighted as far as it shows.
    let shown = shortText(s, 300)
    return FoundLine(text: shown, match: NSIntersectionRange(match, NSRange(location: 0, length: (shown as NSString).length)))
}

/// The found lines of one search, made only for the rows that are drawn: a one-letter query can match a thousand
/// pictures' text, and cutting all their lines on each key took 600 ms (measured, tests/pictures.swift).
struct FoundLines {
    private(set) var query = ""
    private(set) var ids: Set<Int64> = []
    private var made: [Int64: FoundLine?] = [:]
    let lead: Int

    init(lead: Int = foundLead) { self.lead = lead }

    mutating func reset(_ q: String, ids found: Set<Int64>) {
        query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        ids = query.isEmpty ? [] : found
        made = [:]
    }

    /// What a found row shows: a picture's line; for anything else its own title while the match is in sight there, else the
    /// line of the text that holds it, without which the row does not say why it was found. Nil for a match in a link's address alone: the row shows the address already.
    mutating func line(_ e: Entry, store: Store) -> FoundLine? {
        if query.isEmpty || ids.contains(e.id) { return line(e.id, store: store) }
        if let m = made[e.id] { return m }
        let title = shownTitle(e)
        var l = foundLine(title, query, lead: 2 * lead)
        if l == nil || l!.text.hasPrefix("…") && !title.hasPrefix("…"), e.kind != .link {
            l = store.foundTextLine(e.id, query).flatMap { foundLine($0, query, lead: lead) } ?? l
        }
        made[e.id] = l
        return l
    }

    mutating func line(_ id: Int64, store: Store) -> FoundLine? {
        guard ids.contains(id) else { return nil }
        if let m = made[id] { return m }
        let l = store.pictureText(id).flatMap { foundLine($0, query, lead: lead) }
        made[id] = l
        return l
    }
}

/// A found line as a row's title: the match on the system's find highlight (NSColor.findHighlightColor, the yellow
/// that Safari, Notes, Mail and TextEdit put behind a found word) with dark text, as theirs, in light and dark.
func foundTitle(_ f: FoundLine, font: NSFont, color: NSColor) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byTruncatingTail
    let s = NSMutableAttributedString(string: f.text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    if f.match.location != NSNotFound, NSMaxRange(f.match) <= s.length {
        s.addAttributes([.backgroundColor: NSColor.findHighlightColor, .foregroundColor: NSColor.black], range: f.match)
    }
    return s
}
