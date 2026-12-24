// Watching the clipboard. macOS has no notification for a new copy, so changeCount is polled every 0.25 s (it costs
// nothing and reads no content; Paste does the same). Only a changed count leads to a read, and the read runs off the
// main thread, one at a time: reading data another app promised waits for that app (ClipBook's lesson, its
// PasteboardMonitor). macOS 15.4+ can make a programmatic read ask the person (NSPasteboard.accessBehavior, «Paste from
// Other Apps»; not enforced on 27.2.1): reading only after a change keeps that to one read per copy.
import AppKit

enum ReadResult {
    case copy(Snapshot)
    case empty      // nothing yet: Chromium-based apps clear the pasteboard first and write later without a new count
    case own        // our own write, marked inside its items
    case skip       // transient or auto-generated: no person copied it
    case changed    // the count moved during the read; the next poll reads the newer copy
}

final class Monitor {
    let pb: NSPasteboard
    var onCopy: ((Snapshot) -> Void)?
    /// The app in front when the copy was seen; the copying app's own declaration (org.nspasteboard.source) wins.
    var frontApp: () -> String? = { nil }
    /// The count our own last write produced: seen again, it is skipped without reading (Pesty's way); the marker type
    /// inside every item we write catches what this misses.
    var ownCount = -1
    private(set) var lastCount: Int
    private(set) var denied = false
    private var timer: Timer?
    private var queue = DispatchQueue(label: "com.geragaraza.copia.read", qos: .userInitiated)
    private var reading = false
    /// An app that promised its data and hangs holds the read for as long as it hangs (over 70 s measured, no limit of macOS's
    /// own), and nothing copied after it was recorded. A read is left to itself, on a queue of its own, after a third of this when a
    /// newer copy waits (its own data went with that one, and copies made meanwhile were lost but for the last), else after four times this.
    static var patience: TimeInterval = 5
    private var readingSince = Date.distantPast, readID = 0
    private var waiting: (Int, Date, String?)?
    private var emptyCount = -1   // an empty read of this count is still being tried again
    /// A copy on the clipboard that is not in hand yet: not polled, being read, or cleared by an app that has still to
    /// write. Whoever writes over the clipboard now (the paste queue) loses it for good.
    var unread: Bool {
        let c = pb.changeCount
        return reading || waiting != nil || emptyCount == c || (c != lastCount && c != ownCount)
    }
    /// Nothing is unread any more.
    var settled: () -> Void = {}

    init(_ pb: NSPasteboard = .general) {
        self.pb = pb
        lastCount = pb.changeCount   // what is on the clipboard at launch was copied before, not now
    }

    func start(interval: TimeInterval = 0.25) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)   // .common: keeps polling while a menu or a drag tracks the mouse
        timer = t
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// At quit: the copy nobody has in hand yet, read now, in at most a second (another app promised its data and may never
    /// give it). Copied and quit within a moment, it was in no history, and an open queue wrote over it.
    func lastCopy() -> Snapshot? {
        stop()
        guard unread, !denied else { return nil }
        let count = pb.changeCount, pb = pb, front = frontApp()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var got: ReadResult = .empty
        // Beside the read under way, not after it: that one may be waiting for an app that hangs.
        DispatchQueue.global(qos: .userInitiated).async { got = Monitor.read(pb, count: count); done.signal() }
        guard done.wait(timeout: .now() + 1) == .success, case .copy(var s) = got else { return nil }
        if s.source == nil { s.source = front }
        return s
    }

    func poll() {
        let c = pb.changeCount
        if reading, Date().timeIntervalSince(readingSince) > (waiting == nil ? 4 : 0.3) * Self.patience { leaveRead() }
        guard c != lastCount else { return }
        lastCount = c
        if c == ownCount { if !unread { settled() }; return }
        if #available(macOS 15.4, *), pb.name == .general {
            // «Never» in Paste from Other Apps: a read would only be refused; the panel says where to change it.
            denied = pb.accessBehavior == .alwaysDeny
            if denied { settled(); return }
        }
        // An empty read is tried again for 3 s (ClipBook waits 30 polls of 100 ms for Chromium's late writes).
        request(c, Date().addingTimeInterval(3), frontApp())
    }

    private func request(_ count: Int, _ deadline: Date, _ front: String?) {
        if reading { waiting = (count, deadline, front); return }
        reading = true
        readingSince = Date()
        readID += 1
        let pb = pb, id = readID
        queue.async {
            let r = Monitor.read(pb, count: count)
            DispatchQueue.main.async {
                if id == self.readID { self.finished(r, count, deadline, front); return }
                if case .copy(var s) = r { if s.source == nil { s.source = front }; self.onCopy?(s) }   // left, and come after all
            }
        }
    }

    private func leaveRead() {
        readID += 1
        queue = DispatchQueue(label: "com.geragaraza.copia.read", qos: .userInitiated)
        reading = false
        if let w = waiting { waiting = nil; request(w.0, w.1, w.2) } else if !unread { settled() }
    }

    private func finished(_ r: ReadResult, _ count: Int, _ deadline: Date, _ front: String?) {
        reading = false
        emptyCount = -1
        // A copy read whole is kept, also when a newer one is waiting already.
        if case .copy(var s) = r {
            if s.source == nil { s.source = front }
            onCopy?(s)
        }
        if let w = waiting { waiting = nil; request(w.0, w.1, w.2); return }
        if case .empty = r, Date() < deadline {
            emptyCount = count
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if self.pb.changeCount == count && !self.reading { self.request(count, deadline, front) } else if !self.unread { self.settled() }
            }
            return
        }
        if !unread { settled() }
    }

    /// Whether macOS refuses to let Copia read, asked again now: turned back on in System Settings it counted only from the
    /// next copy, and the panel went on saying it was off.
    func checkAllowed() {
        if #available(macOS 15.4, *), pb.name == .general { denied = pb.accessBehavior == .alwaysDeny }
    }

    /// Every item and every type, as the copying app wrote them, except what the system makes up by itself.
    static func read(_ pb: NSPasteboard, count: Int) -> ReadResult {
        guard let items = pb.pasteboardItems, !items.isEmpty else { return .empty }
        var out: [[Rep]] = []
        var concealed = false
        var source: String?
        for it in items {
            let types = it.types.map(\.rawValue)
            if types.contains(NSPasteboard.PasteboardType.own.rawValue) { return .own }
            if types.contains(where: skipMarkers.contains) { return .skip }
            if types.contains(where: concealedMarkers.contains) { concealed = true }
            if source == nil, let s = it.string(forType: .source), !s.isEmpty { source = s }
            let hasPNG = types.contains(NSPasteboard.PasteboardType.png.rawValue)
            var reps: [Rep] = []
            for t in types where !isSynthesized(t) {
                // A TIFF beside a PNG is the same picture, often made on request and several times bigger: not read.
                if hasPNG && t == NSPasteboard.PasteboardType.tiff.rawValue { continue }
                if let d = it.data(forType: .init(t)) { reps.append(Rep(type: t, data: d)) }
            }
            if !reps.isEmpty { out.append(reps) }
        }
        if pb.changeCount != count { return .changed }
        let marks: Set<String> = [NSPasteboard.PasteboardType.source.rawValue, NSPasteboard.PasteboardType.concealed.rawValue]
        if out.allSatisfy({ $0.allSatisfy { ($0.data?.isEmpty ?? true) || marks.contains($0.type) } }) { return .empty }
        return .copy(Snapshot(items: out, source: source, concealed: concealed))
    }
}
