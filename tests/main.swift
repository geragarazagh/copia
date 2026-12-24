// Tests of Copia, built by ./test from the app's own sources (all but main.swift). Only what guards the person's history or pins a
// fault that really happened; nothing else is added (no layout, no looks, no features).
//   copia-tests unit          the store, deleting and undo, editing, the queue, what is copied again, the faults found in roasts
//   copia-tests capture       the monitor on a private named pasteboard
//   copia-tests copy          the one-write copy on a private named pasteboard: items and types, order, files
//   copia-tests qlcrash       the Quick Look crash of 0.4 (shows real windows: a test machine only)
//   copia-tests migrate DIR   a copy of a real history opened with this version's store
import AppKit
import AVKit
import Quartz
import SQLite3
import UniformTypeIdentifiers

let argv = CommandLine.arguments
var failures = 0, passed = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    if ok { passed += 1 } else { failures += 1; print("FAIL \(what())") }
}
func finish(_ name: String) -> Never {
    print(failures == 0 ? "\(name): \(passed) ok" : "\(name): \(failures) failed, \(passed) ok")
    exit(failures == 0 ? 0 : 1)
}
func tmpDir(_ tag: String) -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("clip-test-\(tag)-\(UUID().uuidString.prefix(8))")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
/// Runs the main run loop until `done` or the timeout; true when done.
func wait(_ timeout: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
func testImage(_ text: String, _ rgb: (CGFloat, CGFloat, CGFloat), w: Int = 400, h: Int = 250) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(deviceRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 80), .foregroundColor: NSColor.white])
        .draw(at: NSPoint(x: 30, y: 60))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
func item(_ pairs: [(String, Data)]) -> NSPasteboardItem {
    let it = NSPasteboardItem()
    for (t, d) in pairs { it.setData(d, forType: .init(t)) }
    return it
}
func types(_ pb: NSPasteboard) -> [[String]] { (pb.pasteboardItems ?? []).map { $0.types.map(\.rawValue) } }
let png = NSPasteboard.PasteboardType.png.rawValue, tiff = NSPasteboard.PasteboardType.tiff.rawValue
let furl = NSPasteboard.PasteboardType.fileURL.rawValue, str = NSPasteboard.PasteboardType.string.rawValue
let rtf = NSPasteboard.PasteboardType.rtf.rawValue, html = NSPasteboard.PasteboardType.html.rawValue

/// A store with entries made through the real path (prepare + add), newest last in `specs`.
func seeded(_ dir: URL, _ specs: [(Snapshot, Date)]) -> (Store, [Int64]) {
    let s = try! Store(dir: dir)
    var ids: [Int64] = []
    for (snap, d) in specs { let (e, it) = prepare(snap, dir: dir, at: d)!; ids.append(s.add(e, it)) }
    return (s, ids)
}
func textSnap(_ t: String, app: String? = "com.apple.Safari") -> Snapshot {
    Snapshot(items: [[Rep(type: str, data: Data(t.utf8))]], source: app)
}
func imageSnap(_ d: Data, app: String? = "com.geragaraza.pixlift") -> Snapshot {
    Snapshot(items: [[Rep(type: png, data: d)]], source: app)
}

/// The roast of 2026-12-22, second half: each check failed on the code before it.
func nightTests() {
    let d = tmpDir("night"), fm = FileManager.default
    defer { try? fm.removeItem(at: d) }
    let s = try! Store(dir: d)
    func put(_ snap: Snapshot) -> Int64 { let (e, it) = prepare(snap, dir: d)!; return s.add(e, it) }
    func files(_ sub: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: d.appendingPathComponent(sub).path)) ?? []) }

    // Erased: the picture, the long text and the files made to paste them are off the disk at once, whatever their age, and
    // the words are out of the database's own files.
    let secret = "correct-horse-battery-staple"
    let shot = put(imageSnap(testImage("S", (0.1, 0.2, 0.3)))), other = put(imageSnap(testImage("O", (0.3, 0.2, 0.1))))
    let long = put(textSnap(secret + String(repeating: " long", count: 80_000))), short = put(textSnap(secret))
    _ = entryFiles(s.entry(shot)!, store: s, forOpening: true); _ = entryFiles(s.entry(other)!, store: s, forOpening: true)
    check(files("images").count == 2 && files("blobs").count == 1 && files("paste").count == 2, "before: two pictures, a long text, two paste folders")
    s.delete([shot, long, short]); s.erase([shot, long, short])
    check(files("images").count == 1 && files("blobs").isEmpty && files("paste").count == 1 && files("paste")[0].hasPrefix("\(other)_"), "erased: its files are gone, the others' stay")
    let bytes = ["copia.sqlite", "copia.sqlite-wal"].reduce(Data()) { $0 + ((try? Data(contentsOf: d.appendingPathComponent($1))) ?? Data()) }
    check(bytes.range(of: Data(secret.utf8)) == nil, "erased: the words are not in the database's files either")

    // A NUL is a character of the text, not its end.
    let nul = put(textSnap("before\0after"))
    check(s.entry(nul)!.text == "before\0after" && Store.readTexts([nul], in: d)[nul] == "before\0after" && s.search("after").contains(nul), "a text with a NUL is kept whole")

    // A long address under a page's title is still the address.
    let longURL = "https://example.com/?q=" + String(repeating: "a", count: 3000)
    let lk = put(Snapshot(items: [[Rep(type: str, data: Data(longURL.utf8)), Rep(type: "public.url-name", data: Data("A page".utf8))]], source: "com.apple.Safari"))
    check(s.entries().first { $0.id == lk }?.address == longURL, "a titled link over 2 KB keeps its address in the lists")

    // Several texts in one copy: joined whole, shown whole, edited whole.
    let two = put(Snapshot(items: [[Rep(type: str, data: Data("one".utf8))], [Rep(type: str, data: Data("two".utf8))]], source: "x"))
    let pb = NSPasteboard(name: .init("copia-night-\(getpid())"))
    Copia.write([two, nul].map { (s.entry($0)!, s.reps($0)) }, store: s, to: pb)
    check(pb.string(forType: .string)?.hasPrefix("one\ntwo\n") == true, "joined with another: both of its texts")
    check(s.edit(two, plain: "one\ntwo!", rtf: nil) && s.entry(two)!.text == "one\ntwo!" && s.revert(two) && s.entry(two)!.text == "one\ntwo", "edited whole, and back")

    // A table copied with a picture of itself goes back with its words, and is called by them; a plain picture is a file as before.
    let table = put(Snapshot(items: [[Rep(type: str, data: Data("a\tb\n1\t2".utf8)), Rep(type: html, data: Data("<table></table>".utf8)), Rep(type: png, data: testImage("T", (1, 1, 1)))]], source: "com.microsoft.Excel"))
    Copia.write([(s.entry(table)!, s.reps(table))], store: s, to: pb)
    check(pb.string(forType: .string) == "a\tb\n1\t2" && pb.data(forType: .html) != nil && pb.data(forType: .png) != nil && pb.string(forType: .fileURL) == nil, "a table keeps its text and HTML beside its picture")
    check(shownTitle(s.entries().first { $0.id == table }!) == "a b 1 2", "and its row shows the words")
    Copia.write([(s.entry(other)!, s.reps(other))], store: s, to: pb)
    check(pb.string(forType: .fileURL) != nil && shownTitle(s.entry(other)!) == L("Image"), "a picture alone is a file, as before")
    Copia.cleanPasteFolder(s, launch: true, held: Copia.filesOnClipboard(pb))
    check(Copia.filesOnClipboard(pb).count == 1 && fm.fileExists(atPath: Copia.filesOnClipboard(pb)[0].path), "a launch leaves the file the clipboard names")

    // A copy of more than a hundred pictures is among the pictures.
    let many = (0..<150).map { i in [Rep(type: furl, data: Data("file:///tmp/p\(i).png".utf8))] }
    let lot = put(Snapshot(items: many, source: "com.apple.finder"))
    check(inPane(s.entries().first { $0.id == lot }!, .images), "150 pictures copied in Finder are in Images")

    // Marked by 1Password's older marker; a file's name never hides the file; the menu for Open With writes nothing.
    let was = files("paste").count
    let menu = makeOpenWithMenu([s.entry(nul)!], store: s, target: NSObject(), action: #selector(NSObject.description))
    check(!menu.items.isEmpty && files("paste").count == was, "Open With lists apps without writing the text to a file")
    check(fileName("..hidden/a:b\0c", 40) == "hidden-a-bc" && fileName("...", 40).isEmpty, "a title as a file name")
    check(!isColor("#１２３") && isColor("#123"), "full-width digits are no colour")

    // Links: a style sheet over several lines, and a page of markup that must not hold the copies behind it.
    let sole = "<style>\na { b: c }\n</style><a href=\"https://example.com/x\">Words</a>"
    check(soleLink(sole)?.0 == "https://example.com/x", "a link behind a style sheet of several lines")
    let t0 = Date()
    let heavy = Rep(type: html, data: Data(String(repeating: "<a ", count: 300_000).utf8))
    _ = linkInfo([Rep(type: str, data: Data("word".utf8)), heavy], plain: "word")
    for tag in ["<a ", "<style>", "<!--", "<a href=x>"] { _ = soleLink(String(repeating: tag, count: 64 * 1024 / tag.count)) }
    check(Date().timeIntervalSince(t0) < 1, "a megabyte of open tags takes no time")

    // Picked, then searched away: Return takes what is in sight, never a row nobody sees.
    let pc = PanelController(store: s, monitor: nil, onScreen: false)
    pc.pasteboard = pb
    let apple = put(textSnap("apple pie")), pear = put(textSnap("pear tree"))
    pc.reload()
    pc.sel.click(apple); pc.selectionChanged()
    pc.view.field.stringValue = "pear"; pc.filter()
    pc.pasteSelection(plain: false)
    check(pb.string(forType: .string) == "pear tree", "a pick the search hides is not pasted (\(pb.string(forType: .string) ?? "-"))")
    pc.sel.clear(); pc.sel.click(apple); pc.sel.toggle(pear); pc.filter()
    pc.copySelection()
    check(pb.string(forType: .string) == "apple pie\npear tree", "picks gathered over two searches stay together")

    // The queue: a copy not read yet is not written over; a deleted item is passed over; the same picture is made once.
    let q = PasteQueue(store: s, pasteboard: pb), m = Monitor(pb)
    var hold = false
    q.monitor = m; q.cmdDown = { false }; q.sinceKey = { 100 }; q.sinceFlags = { 100 }; q.sinceClick = { 100 }; q.switched = { false }
    m.settled = { q.clipboardRead() }
    m.onCopy = { _ in hold = true }
    m.poll(); _ = wait(0.3) { !m.unread }
    q.open()
    pb.clearContents(); pb.setString("copied a moment ago", forType: .string)   // the monitor has not polled
    q.add([apple])
    check(pb.string(forType: .string) == "copied a moment ago", "the queue waits for a copy nobody has read")
    m.poll()
    _ = wait(1) { hold && !m.unread }
    _ = wait(0.1) { false }
    check(hold && pb.pasteboardItems?.first?.types.contains(.own) == true, "read, and then its own item takes the clipboard")
    q.add([pear, other]); s.removed = { q.removed($0) }
    s.delete([apple])
    check(q.nextID == pear, "deleted while it waits: the next one is up")
    s.delete([pear]); s.erase([pear])
    check(q.nextID == other, "erased: passed over, the queue does not stand still")
    let made = files("paste").count
    for _ in 0..<3 { _ = pb.string(forType: .fileURL); _ = wait(0.35) { false } }
    check(q.pastes == 0 && files("paste").count == made, "read again and again: no new files each time (\(files("paste").count - made))")
    // The hourly cleaning knows the file it promises without asking for it (an ask counts as a paste).
    q.cmdDown = { true }
    check(q.promisedFiles.count == 1 && q.pastes == 0, "the promised file is known without reading the promise")
    q.cmdDown = { false }
    // Deleted while it is the last one promised: ⌘V finds nothing of it.
    s.delete([other])
    check(q.left == 0 && pb.pasteboardItems?.isEmpty != false, "the last one deleted: its promise leaves the clipboard")
    q.close()
    s.undelete([other])
    // Edited while it waits: the new words are pasted.
    let draft = put(textSnap("first draft"))
    q.open(); q.add([draft])
    s.edit(draft, plain: "second draft", rtf: nil)
    q.add([nul])
    q.close()
    check(pb.string(forType: .string) == "second draft", "edited while it waits: the new text (\(pb.string(forType: .string) ?? "-"))")
    // Two pictures in one write: erasing one leaves the other's file.
    let twin = put(imageSnap(testImage("W", (0.7, 0.2, 0.7))))
    Copia.write([other, twin].map { (s.entry($0)!, s.reps($0)) }, store: s, to: pb)
    s.delete([twin]); s.erase([twin])
    let there = Copia.filesOnClipboard(pb).map { fm.fileExists(atPath: $0.path) }
    check(there == [true, false], "erased: only its own file leaves the clipboard's folder (\(there))")
    // The question says «immediately».
    let aged = { () -> Int64 in let (e, it) = prepare(imageSnap(testImage("A", (0.9, 0.9, 0.1))), dir: d, at: Date(timeIntervalSinceNow: -10 * 86400))!; return s.add(e, it) }()
    let had = files("images").count
    s.eraseOlder(than: .days7)
    check(s.entry(aged) == nil && s.entry(other) != nil && files("images").count == had - 1, "a shorter Keep History erases as thoroughly, and only what is older")
    pb.releaseGlobally()
}

/// The roasts of 2026-12-23 and 24: each check failed on the code before it.
func dayTests() {
    let d = tmpDir("day"), fm = FileManager.default, day = 86400.0
    defer { try? fm.removeItem(at: d) }
    let s = try! Store(dir: d)
    func put(_ snap: Snapshot, at: Date = Date()) -> Int64 { let (e, it) = prepare(snap, dir: d, at: at)!; return s.add(e, it) }
    let pb = NSPasteboard(name: .init("copia-day-\(getpid())"))
    defer { pb.releaseGlobally() }

    // Deleted by hand it stays no longer than the history itself.
    let now = Date(), byHand = put(textSnap("deleted by hand"))
    s.delete([byHand], at: now.addingTimeInterval(-2 * day))
    check(s.olderThan(.day1) == 1 && s.olderThan(.days7) == 0, "a shorter period counts what is in Recently Deleted")
    s.purge(); check(s.entry(byHand) != nil, "30 days: still there")
    s.keep = .day1
    check(daysLeftCount(s.entry(byHand)!, days: s.deletedDays(s.entry(byHand)!)) == 28, "deleted before this version: its label holds")
    s.purge(); check(s.entry(byHand) != nil, "and it stays")
    s.setSetting("deleted.follows", "0")
    check(daysLeftCount(s.entry(byHand)!, days: s.deletedDays(s.entry(byHand)!)) == 1, "its label says a day, not 28")
    s.purge(); check(s.entry(byHand) == nil, "1 Day: gone from Recently Deleted too")
    s.keep = .days30

    // Saved in another app after Open With: the entry has it, and Revert to Original brings the copy back.
    let page = Snapshot(items: [[Rep(type: str, data: Data("as copied".utf8)), Rep(type: html, data: Data("<b>as copied</b>".utf8))]], source: "com.apple.Safari")
    let t = put(page), f = entryFiles(s.entry(t)!, store: s, forOpening: true, toEdit: true)[0]
    func back() -> [Int64] { OpenWith.takeBack(s, now: Date(timeIntervalSinceNow: 2)).changed }
    check(back().isEmpty, "opened and not saved: nothing changes")
    try! Data("written in TextEdit".utf8).write(to: f, options: .atomic)
    let first = OpenWith.takeBack(s); check(first.changed.isEmpty && first.soon, "saved this moment: asked again a second later")
    check(back() == [t] && s.entry(t)!.text == "written in TextEdit" && s.hasOriginal(t), "a saved text is the entry's (\(s.entry(t)!.text))")
    check(back().isEmpty, "taken once")
    Copia.cleanPasteFolder(s, launch: true); check(fm.fileExists(atPath: f.path), "open in another app: a launch leaves its file")
    try! Data("and again".utf8).write(to: f)
    check(back() == [t] && s.entry(t)!.text == "and again", "saved again at once: that too")
    check(s.revert(t) && s.entry(t)!.text == "as copied" && s.reps(t)[0].contains { $0.type == html }, "Revert to Original: the first copy")
    let twoPics = put(Snapshot(items: [[Rep(type: png, data: testImage("P", (0.1, 0.5, 0.2)))], [Rep(type: png, data: testImage("R", (0.6, 0.5, 0.2)))]], source: "x"))
    let pf = entryFiles(s.entry(twoPics)!, store: s, toEdit: true), was = s.reps(twoPics).map { $0[0].file! }
    for (k, u) in pf.enumerated() { try! testImage("Q\(k)", (0.5, 0.1, 0.2), w: 300, h: 200).write(to: u) }
    check(back() == [twoPics] && Set(s.reps(twoPics).map { $0[0].file! }).isDisjoint(with: was), "both pictures of a copy, saved together")
    s.purge(now: Date(timeIntervalSinceNow: 3600))
    check(s.revert(twoPics) && s.reps(twoPics).map { $0[0].file! } == was && was.allSatisfy { fm.fileExists(atPath: d.appendingPathComponent($0).path) }, "and back")
    let pic = put(imageSnap(testImage("P", (0.1, 0.5, 0.2))))
    // Styled, then a picture put in: TextEdit saves a package beside the file.
    let styled = put(Snapshot(items: [[Rep(type: rtf, data: Data("{\\rtf1 {\\b bold} text}".utf8)), Rep(type: str, data: Data("bold text".utf8))]], source: "com.apple.TextEdit"))
    let rf = entryFiles(s.entry(styled)!, store: s, forOpening: true, toEdit: true)[0]
    let withPic = NSMutableAttributedString(string: "bold text and "), at = NSTextAttachment(data: testImage("A", (0, 0, 1)), ofType: "public.png")
    withPic.append(NSAttributedString(attachment: at))
    try! withPic.rtfdFileWrapper(from: NSRange(location: 0, length: withPic.length), documentAttributes: [:])!.write(to: rf.deletingPathExtension().appendingPathExtension("rtfd"), options: .atomic, originalContentsURL: nil)
    try! fm.removeItem(at: rf)
    check(back() == [styled] && s.entry(styled)!.text == "bold text and " && s.reps(styled)[0].contains { $0.type == "com.apple.flat-rtfd" }, "a text with a picture put in comes back with it")
    let again = entryFiles(s.entry(styled)!, store: s, forOpening: true, toEdit: true)[0]
    check(again.pathExtension == "rtfd" && OpenWith.styledText(s.reps(styled), store: s)!.containsAttachments(in: NSRange(location: 0, length: 15)), "opened again, and shown, with its picture (\(again.lastPathComponent))")
    try! OpenWith.styledText(s.reps(styled), store: s)!.rtfdFileWrapper(from: NSRange(location: 0, length: 15), documentAttributes: [:])!.write(to: again, options: .atomic, originalContentsURL: nil)
    let heldNow = s.entry(styled)!.digest
    check(back().isEmpty && s.entry(styled)!.digest == heldNow, "the same text with the same picture saved again is no edit")
    // The .rtf became an .rtfd: parted from its entry, it is one entry of its own, not one more at every save.
    func saveStyled(_ t: String) { let a = NSMutableAttributedString(string: t); a.append(NSAttributedString(attachment: at))
        try! a.rtfdFileWrapper(from: NSRange(location: 0, length: a.length), documentAttributes: [:])!.write(to: rf.deletingPathExtension().appendingPathExtension("rtfd"), options: .atomic, originalContentsURL: nil) }
    s.edit(styled, plain: "bold, edited here", rtf: nil); saveStyled("one "); let own = back(); saveStyled("two and more ")
    check(own.count == 1 && own[0] != styled && back() == own, "a text with a picture, edited here and saved there twice: one entry more (\(own))")
    // Bold made here is not written over by the editor's older copy; one in Recently Deleted takes nothing in.
    let plainOne = put(textSnap("same words")), po = entryFiles(s.entry(plainOne)!, store: s, forOpening: true, toEdit: true)[0]
    s.edit(plainOne, plain: "same words", rtf: Data("{\\rtf1 {\\b same} words}".utf8)); try! Data("other words".utf8).write(to: po)
    let parted = back(); check(parted.count == 1 && parted[0] != plainOne && s.reps(plainOne)[0].contains { $0.type == rtf }, "bold here, saved there: both kept")
    try! Data("same words".utf8).write(to: po); let held2 = s.entry(parted[0])!.digest
    s.edit(parted[0], plain: "same words", rtf: Data("{\\rtf1 {\\b same} words}".utf8))
    check(back().isEmpty && s.reps(parted[0])[0].contains { $0.type == rtf } && s.entry(parted[0])!.digest != held2, "bold here, the same words saved there: still bold")
    let exported = po.deletingLastPathComponent().appendingPathComponent("My export.pdf"); try! Data("x".utf8).write(to: exported)
    s.delete(parted); check(back().isEmpty && s.entry(parted[0])!.deleted != nil, "deleted here and unchanged there: it stays deleted")
    Copia.cleanPasteFolder(s, launch: true, now: Date(timeIntervalSinceNow: 20 * day)); check(fm.fileExists(atPath: exported.path), "an export beside it is the person's")
    try! Data("words after deleting".utf8).write(to: po); let after = back()
    check(after.count == 1 && after != parted && s.entry(after[0])!.deleted == nil, "saved after it was deleted here: in the history, not among the deleted")
    s.delete(after); s.erase(after); check(!fm.fileExists(atPath: po.path), "Delete Immediately takes the file of the entry it became")
    let again2 = put(textSnap("copied twice")), af = entryFiles(s.entry(again2)!, store: s, forOpening: true, toEdit: true)[0]
    check(put(Snapshot(items: [[Rep(type: str, data: Data("copied twice".utf8)), Rep(type: html, data: Data("<i>copied twice</i>".utf8))]], source: "x")) == again2, "copied again with other types: the same entry")
    try! Data("copied twice, corrected".utf8).write(to: af); check(back() == [again2], "and the save still goes into it")
    // Two pictures of a copy reverted here: each save is kept.
    let mf = entryFiles(s.entry(twoPics)!, store: s, toEdit: true)
    s.editPicture(twoPics, item: 0, png: testImage("Z", (0.9, 0.9, 0.2)))
    for (k, u) in mf.enumerated() { try! testImage("W\(k)", (0.2, 0.1, 0.7), w: 320, h: 200).write(to: u) }
    check(back().filter { $0 != twoPics }.count == 2, "both pictures saved after an edit here are kept")
    // What an editor leaves beside the file is not the entry's; the same words saved again are no edit.
    let c = put(Snapshot(items: [[Rep(type: str, data: Data("page words".utf8)), Rep(type: html, data: Data("<b>page words</b>".utf8))]], source: "com.apple.Safari"))
    let cf = entryFiles(s.entry(c)!, store: s, forOpening: true, toEdit: true)[0]
    try! Data("page words".utf8).write(to: cf, options: .atomic)
    check(back().isEmpty && !s.hasOriginal(c) && s.reps(c)[0].contains { $0.type == html }, "typed, taken back and saved: the page's text keeps its HTML")
    try! Data("backup".utf8).write(to: cf.appendingPathExtension("bak")); try! Data("backup".utf8).write(to: URL(fileURLWithPath: cf.path + "~"))
    try! Data("other".utf8).write(to: cf.deletingLastPathComponent().appendingPathComponent("Export.txt"))
    check(back().isEmpty && s.entry(c)!.text == "page words", "a backup and an export beside it are left alone")
    Copia.cleanPasteFolder(s, launch: false, now: Date(timeIntervalSinceNow: 5 * day)); check(fm.fileExists(atPath: cf.path), "not saved yet, its document may stand open for days")
    // Edited here and saved there: both stay.
    check(s.edit(c, plain: "edited in Copia", rtf: nil), "edited here"); try! Data("saved there".utf8).write(to: cf, options: .atomic)
    let both = back()
    check(both.count == 1 && both[0] != c && s.entry(both[0])!.text == "saved there" && s.entry(c)!.text == "edited in Copia", "and saved there: an entry of its own, neither lost")
    try! Data("saved there again".utf8).write(to: cf, options: .atomic)
    check(back() == both && s.entry(both[0])!.text == "saved there again", "the next save goes into that one")
    check({ Copia.cleanPasteFolder(s, launch: false, now: Date(timeIntervalSinceNow: 5 * day)); return fm.fileExists(atPath: cf.path) }(), "its file stays while its app may have it open")
    // A password's files do not outlive a launch.
    var (sec, secIt) = prepare(textSnap("pass word"), dir: d)!; sec.concealed = true
    let sf = entryFiles(s.entry(s.add(sec, secIt))!, store: s, forOpening: true)[0], keepf = entryFiles(s.entry(pic)!, store: s)[0]
    Copia.cleanPasteFolder(s, launch: true)
    check(!fm.fileExists(atPath: sf.path) && fm.fileExists(atPath: keepf.path), "at launch a password's file goes, a picture's stays its day")

    // A letter typed in the preview and taken back is no edit.
    let p = PreviewController(store: s)
    p.host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
    p.open(s.entry(t)!, from: .zero, panelRect: NSRect(x: 100, y: 100, width: 640, height: 500), screen: NSRect(x: 0, y: 0, width: 900, height: 900))
    let tv = p.textForTest!
    tv.setSelectedRange(NSRange(location: 0, length: 0)); tv.insertText("x", replacementRange: tv.selectedRange()); tv.deleteBackward(nil)
    check(!p.revertShown, "typed and taken back: nothing to revert"); p.save()
    check(!s.hasOriginal(t) && s.reps(t)[0].contains { $0.type == html }, "and the copy keeps its HTML")
    tv.insertText("x", replacementRange: NSRange(location: 0, length: 0)); p.revertToOriginal()
    check(tv.string == "as copied" && !p.revertShown, "typed, then Revert: the text as it was (\(tv.string))")
    tv.textStorage!.addAttribute(.underlineStyle, value: 1, range: NSRange(location: 0, length: 2)); tv.didChangeText()
    check(p.revertShown, "underlined by the Font menu: an edit"); p.save()
    check(s.reps(t)[0].contains { $0.type == rtf }, "and is kept with the words"); p.revertToOriginal()
    tv.insertText("x", replacementRange: NSRange(location: 0, length: 0)); p.save()
    check(s.entry(t)!.text == "xas copied", "a real edit is kept")
    p.dismiss()
    // A text of megabytes opens in a moment.
    let big = put(textSnap(String(repeating: "word and word again\n", count: 200_000)))
    let t0 = Date()
    p.open(s.entry(big)!, from: .zero, panelRect: NSRect(x: 100, y: 100, width: 640, height: 500), screen: NSRect(x: 0, y: 0, width: 900, height: 900))
    let took = Date().timeIntervalSince(t0); p.dismiss()
    check(took < 0.8, "a 4 MB text opens without holding the app (\(took) s)")

    // Every file of the pick is gone, or its picture: said, and the clipboard keeps what it had.
    let lost = put(Snapshot(items: [[Rep(type: furl, data: Data("file:///nowhere/at-all.txt".utf8))]], source: "com.apple.finder"))
    // As Safari copies a picture: with its address beside it.
    let faded = put(Snapshot(items: [[Rep(type: png, data: testImage("F", (0.9, 0.5, 0.2))), Rep(type: str, data: Data("https://a.example/p.png".utf8))]], source: "com.apple.Safari")); try! fm.removeItem(at: d.appendingPathComponent(s.entry(faded)!.thumb!))
    let pc = PanelController(store: s, monitor: nil, onScreen: false); pc.pasteboard = pb
    for id in [lost, faded] {
        pb.clearContents(); pb.setString("mine", forType: .string)
        pc.reload(); pc.sel.click(id); pc.selectionChanged(); pc.pasteSelection(plain: false)
        check(pb.string(forType: .string) == "mine" && pc.noteShown != nil, "nothing to paste: said, the clipboard untouched (\(id == lost ? "file" : "picture"))")
    }
    Copia.write([faded, pic].map { (s.entry($0)!, s.reps($0)) }, store: s, to: pb)
    check(pb.pasteboardItems?.count == 1 && Copia.filesOnClipboard(pb).allSatisfy { fm.fileExists(atPath: $0.path) }, "beside another, a lost picture is left out")
    check(pc.windowWillReturnFieldEditor(NSWindow(), to: pc.view.field) is SearchEditor, "Paste by the right button in the search goes as ⌘V does")

    // An app that reads the clipboard as it comes to the front by ⌘Tab, or by a click, pastes nothing.
    let one = put(textSnap("queue one")), two = put(textSnap("queue two"))
    let q = PasteQueue(store: s, pasteboard: pb)
    var v = false, sw = true
    q.switched = { false }; q.cmdDown = { false }; q.sinceKey = { 100 }; q.sinceFlags = { 100 }; q.sinceClick = { 100 }
    q.open(); q.add([lost, faded, one]); check(q.nextID == one, "a lost file and a lost picture are passed over"); q.close()
    q.cmdDown = { true }; q.vDown = { v }; q.switched = { sw }; q.sinceSwitch = { 0.0005 }; q.sinceKey = { 0.001 }; q.sinceFlags = { 0.001 }; q.sinceClick = { 0.001 }
    q.open(); q.add([one, two])
    _ = pb.string(forType: .string); _ = wait(0.3) { false }
    check(q.left == 2, "⌘Tab into an app that looks: nothing used up (\(q.left))")
    v = true
    check(pb.string(forType: .string) == "queue one", "then ⌘V pastes the first"); _ = wait(0.3) { false }
    sw = false; check(q.left == 1 && pb.string(forType: .string) == "queue two", "and the second follows"); _ = wait(0.3) { false }
    q.close()
    q.cmdDown = { false }; q.sinceKey = { 100 }; q.sinceFlags = { 100 }; q.sinceClick = { 100 }; s.edited = { _ in q.checkNext() }
    q.open(); q.add([one, two]); s.edit(one, plain: "queue one, corrected", rtf: nil)
    check(pb.string(forType: .string) == "queue one, corrected", "edited while it waits: the new text is pasted"); q.close(); s.revert(one); s.edited = nil
    q.cmdDown = { true }; q.sinceKey = { 0.001 }; q.sinceFlags = { 0.001 }; q.sinceClick = { 0.001 }
    v = false; sw = true; q.sinceSwitch = { 0.2 }
    q.open(); q.add([one, two]); _ = wait(0.05) { false }
    check(pb.string(forType: .string) == "queue one", "⌘V just after ⌘Tab, read when V is up again"); _ = wait(0.3) { false }
    check(q.left == 1, "is a paste: the next one is another item (\(q.left))")
    q.close()

    // The page a text came from is no part of what it is: copied in Chrome and in Notes it is one entry; kept twins become one.
    func fromPage(_ t: String, _ u: String) -> Snapshot { Snapshot(items: [[Rep(type: str, data: Data(t.utf8)), Rep(type: "org.chromium.source-url", data: Data(u.utf8))]], source: "com.google.Chrome") }
    let web = put(fromPage("one sentence", "https://a.example/1"))
    check(s.entry(web)!.page == "https://a.example/1" && put(fromPage("one sentence", "https://b.example/2")) == web && put(textSnap("one sentence", app: "com.apple.Notes")) == web, "the same words from two pages and from Notes")
    do {
        let o = tmpDir("twins"); defer { try? fm.removeItem(at: o) }
        var os: Store! = try! Store(dir: o)
        let (e, it) = prepare(textSnap("kept twice"), dir: o, at: now.addingTimeInterval(-60))!
        _ = os.add(e, it); os = nil
        var db: OpaquePointer?
        sqlite3_open(o.appendingPathComponent("copia.sqlite").path, &db)
        sqlite3_exec(db, """
            INSERT INTO entries(copied, app, kind, title, text, bytes, count, digest, url, ckey, chars)
              SELECT copied + 30, 'com.google.Chrome', kind, title, text, bytes, count, 'web', 'https://a.example/1', ckey || '|page', chars FROM entries;
            INSERT INTO reps(entry, item, type, data) SELECT 2, item, type, data FROM reps WHERE entry = 1; PRAGMA user_version = 6;
            """, nil, nil, nil)
        sqlite3_close(db)
        os = try! Store(dir: o)
        check(os.entries().map(\.id) == [2] && os.entry(2)!.page != nil && os.reps(2).count == 1, "twins of version 6 are one, the newest (\(os.entries().map(\.id)))")
    }
    // What goes by its age goes as thoroughly as by hand; a period of a newer Copia deletes nothing.
    let old = "an-old-password-of-long-ago"
    _ = put(textSnap(old), at: now.addingTimeInterval(-40 * day))
    s.setSetting("keep", "5y"); s.purge(); check(s.search(old).count == 1, "a keep period nobody here knows: nothing goes")
    s.keep = .days30; s.purge()
    let disk = ["copia.sqlite", "copia.sqlite-wal"].reduce(Data()) { $0 + ((try? Data(contentsOf: d.appendingPathComponent($1))) ?? Data()) }
    check(s.search(old).isEmpty && disk.range(of: Data(old.utf8)) == nil, "gone with time: its words are out of the file")
    // Found only in Recently Deleted: the other keyboard layouts are still tried.
    let ru = put(textSnap("привет")), gone = put(textSnap("ghbdtn")); s.delete([gone])
    let found = s.find("ghbdtn", among: Set(s.entries().map(\.id))) { _ in ["привет"] }
    check(found.hits.contains(ru) && found.query == "привет", "a match nobody sees does not stop the search")
    // A picture with its app's own data goes back with it.
    let slide = put(Snapshot(items: [[Rep(type: png, data: testImage("K", (0.3, 0.3, 0.9))), Rep(type: "com.apple.iWork.TSPNativeData", data: Data("native".utf8)), Rep(type: html, data: Data("<img>".utf8))]], source: "com.apple.iWork.Keynote"))
    Copia.write([(s.entry(slide)!, s.reps(slide))], store: s, to: pb)
    check(pb.data(forType: .init("com.apple.iWork.TSPNativeData")) == Data("native".utf8) && pb.data(forType: .html) == nil && pb.string(forType: .fileURL) != nil, "a Keynote object is still one in Keynote, a picture elsewhere")
    // Nowhere to paste: said (App), not nothing.
    let paster = Paster(); var missed = 0; paster.missed = { missed += 1 }
    paster.paste(into: nil); check(missed == 1, "no app to paste into: it is told")

    // A clock gone forward: nothing is cleaned by age for a day, and a clock set right again loses nothing.
    do {
        let c = tmpDir("clock"); defer { try? fm.removeItem(at: c) }
        let cs = try! Store(dir: c)
        func due(_ days: Double) -> Bool { cs.clockSettled(now: now.addingTimeInterval(days * day)) }
        check(due(0) && due(1.0 / 24) && due(2.5), "a clock that goes on, a weekend asleep: cleaned as ever")
        check(!due(400) && !due(400.5) && due(2.6) && due(2.7), "a year ahead: nothing is cleaned; set right, it goes on")
        check(!due(20) && !due(20.9) && due(21.1) && due(21.2), "a holiday: a day later")
        check(!due(30) && due(40) && !due(50) && due(60), "opened once in ten days: cleaned every other time, not never")
        check(!due(70) && !due(470) && !due(470.5), "a year ahead after a holiday: that waits too"); _ = due(72)
        cs.removeSetting("clock"); let (oe, oi) = prepare(textSnap("the newest"), dir: c, at: now)!; _ = cs.add(oe, oi)
        check(!due(100), "the first cleaning of this version goes by the newest copy")
        // An id of a file still open elsewhere is not given to another copy.
        try! fm.createDirectory(at: c.appendingPathComponent("paste/41_open-x"), withIntermediateDirectories: true)
        let again = try! Store(dir: c), (e, it) = prepare(textSnap("new"), dir: c, at: now)!
        check(again.add(e, it) == 42, "the id of an erased entry open in another app is not used again")
    }
    // A damaged file is told, and nothing is cleaned out of it.
    do {
        let b = tmpDir("damage"); defer { try? fm.removeItem(at: b) }
        var bs: Store! = try! Store(dir: b)
        for i in 0..<300 { let (e, it) = prepare(textSnap("copy \(i) " + String(repeating: "x", count: 3000)), dir: b, at: now.addingTimeInterval(-60 * day))!; _ = bs.add(e, it) }
        check(!Store.isDamaged(in: b) && !bs.damaged, "a sound file is sound")
        bs = nil
        let f = b.appendingPathComponent("copia.sqlite"), h = try! FileHandle(forUpdating: f)
        for page in 40..<120 { try! h.seek(toOffset: UInt64(page * 4096)); try! h.write(contentsOf: Data(repeating: 0xEE, count: 4096)) }
        try! h.close()
        check(Store.isDamaged(in: b), "a damaged one is found out")
        if let ds = try? Store(dir: b) {
            var told = 0; ds.onDamage = { told += 1 }
            let n = ds.entries().count, before = ds.damaged
            check(before == (n < 300), "and by a read that breaks off (\(n))")
            ds.setDamaged(); check(told <= 1 && (before || told == 1), "told once"); ds.eraseOlder(than: .day1); check(!ds.purge() && ds.entries().count == n, "nothing is cleaned out of it")
        } else { check(false, "the store with a damaged page opens") }
    }
    dayCopyTests(now: now)

    // Copied and quit at once.
    let m = Monitor(pb)
    pb.clearContents(); pb.setString("copied, then quit", forType: .string)
    check(m.lastCopy().flatMap { prepare($0, dir: d) }?.0.text == "copied, then quit", "the copy nobody has read is read at quit")
}

// MARK: the copy of the history

// Each way a base can be damaged, and that nothing removed for good is found in the copy.
func dayCopyTests(now: Date) {
    let fm = FileManager.default
    let base = "copia.sqlite", kept = "copia-copy.sqlite"
    func files(_ d: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasPrefix("copia") && !$0.hasPrefix(base) }.sorted() }
    func has(_ d: URL, _ s: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { (try? Data(contentsOf: d.appendingPathComponent($0)))?.range(of: Data(s.utf8)) != nil }.sorted()
    }
    func add(_ s: Store, _ t: String, _ ago: Double = 60) -> Int64 {
        let (e, it) = prepare(textSnap(t), dir: s.dir, at: now.addingTimeInterval(-ago))!
        return s.add(e, it)
    }
    func long(_ i: Int) -> String { "copy \(i) " + String(repeating: "x\(i) ", count: 700) }
    func spoil(_ d: URL, _ pages: Range<Int>) {
        let h = try! FileHandle(forUpdating: d.appendingPathComponent(base))
        for p in pages { try! h.seek(toOffset: UInt64(p * 4096)); try! h.write(contentsOf: Data(repeating: 0xEE, count: 4096)) }
        try! h.close()
    }
    func made(_ tag: String, _ n: Int) -> (URL, Store) {
        let d = tmpDir("copy-" + tag), s = try! Store(dir: d)
        for i in 0..<n { _ = add(s, long(i), Double(n - i) + 100) }
        check(s.copyDue() && s.copied == nil && Store.writeCopy(in: d) && s.keepCopy() && !s.copyDue() && s.copied != nil, "\(tag): the copy is made")
        return (d, s)
    }
    // Its rights, its day, and what is removed for good.
    do {
        let (d, s) = made("wiped", 40); defer { try? fm.removeItem(at: d) }
        let mode = (try! fm.attributesOfItem(atPath: d.appendingPathComponent(kept).path)[.posixPermissions] as! Int)
        check(mode == 0o600 && files(d) == [kept], "only its owner may read it, and it is one file")
        check(!s.copyDue(now: Date().addingTimeInterval(80_000)) && s.copyDue(now: Date().addingTimeInterval(90_000)) && s.copyDue(now: Date().addingTimeInterval(-9_000)), "once a day; a clock set back does not stop it")
        let secret = add(s, "hunter2-secret-phrase " + long(1)); _ = Store.writeCopy(in: d); s.keepCopy()
        check(has(d, "hunter2-secret-phrase").contains(kept), "a copy made now has the newest words")
        s.delete([secret]); s.erase([secret])
        check(has(d, "hunter2-secret-phrase").isEmpty, "erased, they are in no file: \(has(d, "hunter2-secret-phrase"))")
        let meanwhile = add(s, "written-while-copying " + long(2)); _ = Store.writeCopy(in: d); s.delete([meanwhile]); s.erase([meanwhile]); s.keepCopy()
        check(has(d, "written-while-copying").isEmpty, "erased while the copy was being written, neither")
        let old = add(s, "the-old-one", 60 * 86400); _ = Store.writeCopy(in: d); s.keepCopy()
        check(has(d, "the-old-one").contains(kept) && s.purge(now: now) && s.entry(old) == nil && has(d, "the-old-one").isEmpty, "gone by its age, gone from the copy")
        let all = s.entries().map(\.id); s.delete(all); s.erase(all)
        check(!all.isEmpty && has(d, "copy 7 ").isEmpty && fm.fileExists(atPath: d.appendingPathComponent(kept).path), "the whole history wiped: nothing in the copy")
        _ = add(s, "one more"); _ = Store.writeCopy(in: d); s.keepCopy(); let gone = add(s, "locked-in"); _ = Store.writeCopy(in: d); s.keepCopy()
        chmod(d.appendingPathComponent(kept).path, 0o400); s.delete([gone]); s.erase([gone])
        check(!fm.fileExists(atPath: d.appendingPathComponent(kept).path), "a copy that cannot be written goes whole")
    }
    // Pages in the middle spoiled: what the copy has is all there, and what is newer and can be read too.
    do {
        var (d, s): (URL, Store?) = made("middle", 300); defer { try? fm.removeItem(at: d) }
        let secret = s!.entries().first { s!.text($0.id).hasPrefix("copy 5 ") }!.id; s!.delete([secret]); s!.erase([secret])
        let last = s!.entries().first { s!.text($0.id).hasPrefix("copy 299 ") }!.id, edited = s!.entries().first { s!.text($0.id).hasPrefix("copy 298 ") }!.id
        _ = s!.edit(edited, plain: "corrected since", rtf: nil); s!.delete([last]); s!.setSetting("order", "oldest-test")
        let new = add(s!, "copied after the copy", 1), count = s!.count() + s!.count(deleted: true); s = nil
        spoil(d, 60..<110)
        check(Store.isDamaged(in: d), "damaged in the middle")
        s = try! Store(dir: d); s!.setDamaged()
        check(s!.mend() && !s!.damaged && !Store.isDamaged(in: d), "it is mended in use")
        check(s!.count() + s!.count(deleted: true) == count, "nothing is missing (\(s!.count() + s!.count(deleted: true)) of \(count))")
        check(s!.text(new) == "copied after the copy" && s!.reps(new).first?.isEmpty == false, "a newer one is there too")
        check(s!.entry(last)?.deleted != nil && s!.text(edited) == "corrected since" && s!.hasOriginal(edited) && s!.setting("order") == "oldest-test", "a later delete, an edit, a setting as well")
        check(s!.entry(secret) == nil && s!.text(s!.entries().first { s!.text($0.id).hasPrefix("copy 100 ") }!.id) == long(100), "the erased one is not back, the others are whole")
        check(s!.search("copied after").contains(new) && s!.setting("mended") != nil && files(d) == [kept], "it is found by the search, and no half is left")
        let more = add(s!, "and it goes on"); check(more > new && s!.text(more) == "and it goes on", "new copies come in"); s = nil
        check((try? Store(dir: d))?.text(more) == "and it goes on", "after a new start too")
    }
    // The last page of long texts spoiled: SQLite reads it without an error, and what it gives is not taken for an edit.
    do {
        var (d, s): (URL, Store?) = made("tail", 60); defer { try? fm.removeItem(at: d) }
        let was = Dictionary(uniqueKeysWithValues: s!.entries().map { ($0.id, s!.text($0.id)) }); s = nil
        var db: OpaquePointer?; sqlite3_open(d.appendingPathComponent(base).path, &db); sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil); sqlite3_close(db)
        let u = d.appendingPathComponent(base); var bytes = [UInt8](try! Data(contentsOf: u)), hit = 0
        for p in 3..<bytes.count / 4096 where bytes[p * 4096..<p * 4096 + 4] == [0, 0, 0, 0] && hit < 20 { for i in 4..<4096 { bytes[p * 4096 + i] = 0xEE }; hit += 1 }
        for i in 0..<4096 { bytes[2 * 4096 + i] = 0xEE }   // and one that shows as damage
        try! Data(bytes).write(to: u)
        check(hit == 20 && Store.mend(in: d), "mended with the ends of long texts spoiled"); s = try? Store(dir: d)
        check(was.allSatisfy { s!.text($0.key) == $0.value }, "every text is as it was (\(was.filter { s!.text($0.key) != $0.value }.count) are not)")
    }
    // The search's own table spoiled: the newer entries come over all the same, and are found.
    do {
        var (d, s): (URL, Store?) = made("search", 40); defer { try? fm.removeItem(at: d) }
        let new = (0..<30).map { add(s!, "later thing \($0) " + long($0), 1) }; s = nil
        var db: OpaquePointer?, st: OpaquePointer?; sqlite3_open(d.appendingPathComponent(base).path, &db)
        sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        sqlite3_prepare_v2(db, "SELECT rootpage FROM sqlite_schema WHERE name = 'search_text'", -1, &st, nil); sqlite3_step(st)
        let root = Int(sqlite3_column_int(st, 0)); sqlite3_finalize(st); sqlite3_close(db)
        spoil(d, (root - 1)..<root)
        check(Store.mend(in: d), "mended with the search's table spoiled"); s = try? Store(dir: d)
        check(new.allSatisfy { s!.text($0).hasPrefix("later thing") && s!.reps($0).first?.isEmpty == false } && s!.search("later thing").count == 30, "the newer ones are there and found (\(s!.search("later thing").count))")
    }
    // Cut to nothing.
    do {
        let d = made("empty", 25).0; defer { try? fm.removeItem(at: d) }
        for f in [base, base + "-wal", base + "-shm"] { unlink(d.appendingPathComponent(f).path) }
        fm.createFile(atPath: d.appendingPathComponent(base).path, contents: Data())
        check((try? Store(dir: d))?.count() == 25, "a base of no bytes is not taken for a new history")
    }
    // The head of the file gone: the base does not open at all.
    do {
        let d = made("head", 60).0; defer { try? fm.removeItem(at: d) }
        spoil(d, 0..<3)
        check((try? Store(dir: d)) == nil || Store.isDamaged(in: d), "past opening")
        check(Store.mend(in: d) && (try? Store(dir: d))?.count() == 60, "mended from the copy alone")
        check(!Store.mend(in: d), "a sound base is not touched")
        spoil(d, 0..<3); let h = try! FileHandle(forUpdating: d.appendingPathComponent(kept)); try! h.write(contentsOf: Data(repeating: 1, count: 9000)); try! h.close()
        let was = try! Data(contentsOf: d.appendingPathComponent(base))
        check(!Store.mend(in: d) && (try! Data(contentsOf: d.appendingPathComponent(base))) == was, "a damaged copy mends nothing, and the base stays as it was")
        check(!Store.writeCopy(in: d), "a damaged base gives no copy")
        // Thrown away by hand.
        try! fm.removeItem(at: d.appendingPathComponent(base)); _ = try! Store(dir: d)
        check(!fm.fileExists(atPath: d.appendingPathComponent(kept).path), "a base removed by hand does not live on in the copy")
    }
}

// MARK: unit

func unit() {
    // Store: WAL, permissions, dedupe, Recently Deleted, retention, orphan files.
    let dir = tmpDir("store")
    let img = testImage("1", (0.1, 0.4, 0.9))
    let now = Date()
    let (st, ids) = seeded(dir, [(textSnap("alpha"), now.addingTimeInterval(-40 * 86400)), (imageSnap(img), now.addingTimeInterval(-60)),
                                 (textSnap("beta"), now)])
    check(st.entries().map(\.title) == ["beta", L("Image"), "alpha"], "newest first \(st.entries().map(\.title))")
    let mode = (try? FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) ?? 0
    check(mode == 0o700, "store folder 0700 (\(String(mode, radix: 8)))")
    let jm = Process(); jm.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    jm.arguments = [dir.appendingPathComponent("copia.sqlite").path, "PRAGMA journal_mode;"]
    let pipe = Pipe(); jm.standardOutput = pipe; try? jm.run(); jm.waitUntilExit()
    check(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.contains("wal") == true, "WAL")
    let imgEntry = st.entries().first { $0.kind == .image }!
    check(imgEntry.thumb == "images/" + sha(img) + ".png" && FileManager.default.fileExists(atPath: dir.appendingPathComponent(imgEntry.thumb!).path),
          "image stored as PNG named by its SHA-256")
    check(imgEntry.width == 400 && imgEntry.height == 250, "image size")
    // The same image as TIFF only (as Safari copies) is the same picture once converted: one file, one entry.
    let tiffData = NSBitmapImageRep(data: img)!.tiffRepresentation!
    let (e2, it2) = prepare(Snapshot(items: [[Rep(type: tiff, data: tiffData)]], source: nil), dir: dir)!
    check(it2[0].map(\.type) == [png], "TIFF alone kept as PNG")
    let again = st.add(e2, it2)
    let pngFiles = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("images").path))?.count ?? 0
    check(pngFiles <= 2, "image files deduped (\(pngFiles))")
    let n0 = st.entries().count
    let id3 = st.add(prepare(textSnap("alpha"), dir: dir)!.0, prepare(textSnap("alpha"), dir: dir)!.1)
    check(st.entries().count == n0 && id3 == ids[0] && st.entries().first?.id == ids[0], "same copy again = moved to the top, no twin")
    st.delete([ids[2]])
    check(!st.entries().contains { $0.id == ids[2] } && st.entries(deleted: true).map(\.id) == [ids[2]], "delete into Recently Deleted")
    st.undelete([ids[2]]); check(st.entries().contains { $0.id == ids[2] }, "undelete")
    st.delete([ids[1]], at: now.addingTimeInterval(-31 * 86400))
    if again != ids[1] { st.delete([again], at: now.addingTimeInterval(-31 * 86400)) }
    check(st.keep == .days30, "keep history: 30 days by default")
    st.keep = .forever
    let reopened = try! Store(dir: dir)
    check(reopened.keep == .forever, "keep setting stored")
    do {   // a shorter period asks first when it would remove copies (settings.swift, keepChanged): how many
        let kdir = tmpDir("keep")
        let (ks, _) = seeded(kdir, [(textSnap("old"), Date().addingTimeInterval(-3 * 86400)), (textSnap("new"), Date())])
        check(ks.olderThan(.day1) == 1 && ks.olderThan(.days7) == 0 && ks.olderThan(.forever) == 0, "copies a shorter period would remove")
        try? FileManager.default.removeItem(at: kdir)
    }
    reopened.keep = .days30
    // Delete and undo through the panel's controller (no window).
    let ddir = tmpDir("delete")
    let base = now.addingTimeInterval(-600)
    let (ds, did) = seeded(ddir, (0..<6).map { (textSnap("item \($0)"), base.addingTimeInterval(Double($0))) })
    let pc = PanelController(store: ds, monitor: nil, onScreen: false)
    let shown0 = pc.shown.map(\.id)
    check(shown0 == did.reversed(), "panel lists newest first")
    pc.mouseDown(row: 2, flags: [], clicks: 1); pc.mouseDown(row: 4, flags: .command, clicks: 1)   // row 0 is the «Today» head
    let picked = pc.sel.order
    check(picked == [shown0[1], shown0[3]], "click + ⌘-click \(picked)")
    pc.deleteSelection()
    check(pc.shown.count == 4 && pc.sel.order == [shown0[2]], "⌘⌫: gone, the next row takes the selection \(pc.sel.order)")
    check(ds.entries(deleted: true).count == 2, "⌘⌫ goes to Recently Deleted")
    appUndo.removeAllActions()
    check(pc.undoDelete() && pc.shown.map(\.id) == shown0 && pc.sel.order == picked, "⌘Z: back in place, picked as before")
    // One undo for the app (appUndo): a panel deletion comes back through the undo the big window's Edit menu uses.
    pc.sel.clear(); pc.mouseDown(row: 2, flags: [], clicks: 1)
    pc.deleteSelection()
    _ = wait(0.05) { false }   // the undo group closes at the end of the run loop's turn, as after a key press
    check(appUndo.canUndo && ds.entries(deleted: true).count == 1, "a panel deletion is on the app's undo (\(appUndo.canUndo), \(ds.entries(deleted: true).count), picks \(pc.sel.order.count))")
    appUndo.undo()
    check(ds.entries(deleted: true).isEmpty && pc.shown.map(\.id) == shown0, "undone from the app's undo: back")
    pc.sel.clear(); pc.selectAll(); check(pc.sel.order == did, "⌘A in copy order")
    check(pc.listChange(["h", "a", "b", "c"], ["h", "c"]) == .removed([1, 2]) && pc.listChange(["h", "c"], ["h", "a", "b", "c"]) == .inserted([1, 2])
          && pc.listChange(["a", "b"], ["b", "a"]) == nil, "a deletion and its undo are told apart from any other change (animated)")
    pc.mouseDown(row: 1, flags: [], clicks: 1)
    check(pc.sel.order == did, "a plain click on a picked row keeps the set until the mouse goes up")
    pc.mouseUp(); check(pc.sel.order == [shown0[0]], "…then picks the one row")

    // Editing a text (the Space preview): saved in place, the original kept once, reverted on demand.
    let edir = tmpDir("edit")
    let (es, eids) = seeded(edir, [(textSnap("first copy"), now), (Snapshot(items: [[Rep(type: rtf, data: Data("{\\rtf1 {\\b bold} text}".utf8)),
                                   Rep(type: str, data: Data("bold text".utf8))]], source: "com.apple.TextEdit"), now.addingTimeInterval(1))])
    es.edit(eids[0], plain: "edited copy", rtf: nil)
    var ee = es.entries().first { $0.id == eids[0] }!
    check(ee.title == "edited copy" && es.hasOriginal(eids[0]) && es.reps(eids[0]).first?.map(\.type) == [str], "edit: new text, original kept \(ee.title)")
    es.edit(eids[0], plain: "edited twice", rtf: nil)
    es.revert(eids[0])
    ee = es.entries().first { $0.id == eids[0] }!
    check(ee.title == "first copy" && !es.hasOriginal(eids[0]) && es.entries().map(\.id) == eids.reversed(), "revert: the first original back, the list order kept")

    // Faults found on 2026-12-22 (Claude Duet's reading).
    do {
        let d = tmpDir("faults"), day = 86400.0
        var fs: Store! = try! Store(dir: d)
        func put(_ t: String, at: Date = Date(), concealed: Bool = false) -> Int64 {
            let (e, it) = prepare(textSnap(t), dir: d, at: at)!
            var c = e; c.concealed = concealed
            return fs.add(c, it)
        }
        // Deleted on day 29 of a 30-day history: its own 30 days, as the label says; put back, not gone within the hour.
        let t0 = Date(), aged = put("aged", at: t0.addingTimeInterval(-29 * day))
        fs.delete([aged]); fs.purge(now: t0.addingTimeInterval(2 * day))
        check(fs.entry(aged) != nil, "Recently Deleted keeps an old copy for its 30 days")
        fs.purge(now: t0.addingTimeInterval(31 * day)); check(fs.entry(aged) == nil, "and lets it go after them")
        let back = put("back", at: t0.addingTimeInterval(-40 * day)); fs.delete([back]); fs.undelete([back]); fs.purge()
        check(fs.entry(back) != nil, "put back past the keep period: stays")
        // A concealed text copied again from a place that does not mark it stays concealed.
        let pw = put("s3cret pass", concealed: true)
        var (pe, pit) = prepare(textSnap("s3cret pass"), dir: d)!; pe.concealed = false; pe.digest = "other"
        check(fs.add(pe, pit) == pw && fs.entry(pw)!.concealed, "a password copied again unmarked stays concealed")
        // The id of an erased newest entry is not given to the next copy.
        let gone = put("gone"); fs.erase([gone]); check(fs.entry(gone) != nil, "only what is in Recently Deleted is erased"); fs.delete([gone]); fs.erase([gone]); check(put("next") > gone, "an erased id is not used again")
        // Two links under the same words are two things, and the bare words a third; kept ones get the new key.
        func link(_ u: String) -> Int64 {
            var (e, it) = prepare(textSnap("Read more"), dir: d)!
            e.kind = .link; e.url = u; e.digest = u; e.key = linkKey(e.key!, u)
            return fs.add(e, it)
        }
        let l1 = link("https://a.example/1"), l2 = link("https://b.example/2"), w = put("Read more")
        check(Set([l1, l2, w]).count == 3 && link("https://a.example/1") == l1 && fs.entry(l1)!.url == "https://a.example/1", "links with the same words")
        // One damaged read: nothing is deleted by an answer that broke off.
        let pic = d.appendingPathComponent("images/kept.png")
        try! Data([1]).write(to: pic)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: pic.path)
        var raw: OpaquePointer?
        sqlite3_open(d.appendingPathComponent("copia.sqlite").path, &raw)
        sqlite3_exec(raw, "ALTER TABLE originals RENAME TO originals_x", nil, nil, nil)
        fs.purge(); check(FileManager.default.fileExists(atPath: pic.path), "a purge that cannot read every name deletes no file")
        sqlite3_exec(raw, "ALTER TABLE originals_x RENAME TO originals", nil, nil, nil)
        fs.purge(); check(!FileManager.default.fileExists(atPath: pic.path), "read whole, the orphan goes")
        // Another writer at launch: waited for.
        fs = nil
        sqlite3_exec(raw, "PRAGMA journal_mode = DELETE; BEGIN EXCLUSIVE", nil, nil, nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { sqlite3_exec(raw, "COMMIT", nil, nil, nil) }
        check((try? Store(dir: d)) != nil, "a busy history is waited for at launch")
        sqlite3_close(raw)
        // More texts than the counter keeps: the second asking is answered from the first.
        let many = (0..<5200).map { i -> Entry in var e = prepare(textSnap("n\(i)"), dir: d)!.0; e.digest = "many\(i)"; return e }
        var done = false
        TextStats.shared.prepare(many) { done = true }
        while !done { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        var big = many[0]; big.bytes = TextStats.inline + 1
        check(TextStats.shared.counts(big) != nil, "⌘A over 5 200 texts: the first counts are still there after the last")
        // A text opened with Open With and saved is the person's work.
        let work = d.appendingPathComponent("paste/work"); try! FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try! Data("x".utf8).write(to: work.appendingPathComponent("a.txt"))
        try! FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: work.path)
        let st2 = try! Store(dir: d)
        Copia.cleanPasteFolder(st2, launch: true); check(FileManager.default.fileExists(atPath: work.path), "a saved Open With file outlives a launch")
        Copia.cleanPasteFolder(st2, launch: true, now: Date(timeIntervalSinceNow: 31 * day)); check(!FileManager.default.fileExists(atPath: work.path), "and goes after 30 days")
        try? FileManager.default.removeItem(at: d)
    }
    nightTests()
    dayTests()
    // The paste folder: older than a day goes, the rest stays; at launch those of an entry that is gone go too.
    let pdir = tmpDir("paste")
    let ps = try! Store(dir: pdir)
    let old = pdir.appendingPathComponent("paste/old"), fresh = pdir.appendingPathComponent("paste/new")
    for d in [old, fresh] { try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    try! FileManager.default.setAttributes([.creationDate: now.addingTimeInterval(-25 * 3600)], ofItemAtPath: old.path)
    Copia.cleanPasteFolder(ps, launch: false)
    check(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: fresh.path), "paste files: 24 h")
    Copia.cleanPasteFolder(ps, launch: true)
    check(!FileManager.default.fileExists(atPath: fresh.path), "paste files: those of no entry go at launch")

    for d in [dir, ddir, pdir] { try? FileManager.default.removeItem(at: d) }
    orderTests()
    queueTests()
    // ⌘ shortcuts whatever the layout: a Cyrillic «ф» on the A key is read as «a» (macOS 27.2: ⌘A did nothing).
    do {
        func cmd(_ ch: String, _ code: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                             characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!
        }
        check(shortcutKey(cmd("ф", 0)) == "a", "⌘ф reads as ⌘A (\(shortcutKey(cmd("ф", 0))))")
        check(shortcutKey(cmd("с", 8)) == "c", "⌘с reads as ⌘C")
        check(shortcutKey(cmd("a", 0)) == "a" && shortcutKey(cmd(",", 43)) == ",", "Latin keys stay as they are")
    }
    finish("unit")
}

/// The paste queue (queue.swift) on a private pasteboard: the next item is promised, an ask after a key is a paste and
/// moves the queue on once the asks stop, an ask with no key behind it only gets the data, several asks of one paste
/// count once, and closing leaves the item on the clipboard as ordinary data.
func queueTests() {
    let dir = tmpDir("queue")
    let now = Date()
    let (st, ids) = seeded(dir, [(textSnap("first line"), now), (textSnap("second line"), now.addingTimeInterval(1)),
                                 (imageSnap(testImage("q", (0, 0.5, 1))), now.addingTimeInterval(2)), (textSnap("last"), now.addingTimeInterval(3))])
    let pb = NSPasteboard(name: .init("com.geragaraza.copia.queue.\(getpid())"))
    let q = PasteQueue(store: st, pasteboard: pb)
    var key = 100.0   // seconds since the last key press, as CGEventSource would say
    q.sinceKey = { key }
    q.sinceClick = { 100 }; q.switched = { false }
    q.sinceFlags = { 100 }; q.switched = { false }
    var cmd = false   // ⌘ held now
    q.cmdDown = { cmd }
    var events: [String] = []
    q.onChange = { c in
        switch c { case .opened: events.append("open"); case .added(let i): events.append("add\(i)"); case .pasted(let i): events.append("paste\(i)"); case .closed: events.append("close") }
    }
    var emptied = 0
    q.onEmptied = { emptied += 1 }
    func settle() { _ = wait(PasteQueue.settle + 0.25) { false } }
    q.add([ids[0]])
    check(q.ids.isEmpty && events.isEmpty, "closed: copies do not join")
    q.open()
    q.add([ids[0], ids[1]])
    check(q.left == 2 && pb.pasteboardItems?.first?.types.contains(.own) == true, "two in the queue, the first on the clipboard, marked as ours")
    // A read with no key behind it (another clipboard tool, a background check): the data, but no paste.
    _ = wait(0.05) { false }
    check(pb.string(forType: .string) == "first line" && q.asks >= 1 && q.pastes == 0, "a read with no key: served, not a paste")
    settle()
    check(q.pasted == 0, "the queue stays on the first item")
    // ⌘V: a key after the item was placed; the app reads plain text and then RTF and HTML: one paste.
    key = 0.01
    _ = pb.string(forType: .string); _ = pb.data(forType: .rtf); _ = pb.string(forType: .string)
    check(q.pastes == 1 && q.pasted == 0, "one paste counted for several reads, the next item waits for them to stop")
    settle()
    check(q.pasted == 1 && pb.string(forType: .string) == "second line" && events.contains("paste0"), "then the second item takes its place")
    // A copy while it waits joins the end; the clipboard still gives the queue's next item.
    key = 100
    q.add([ids[2]])
    check(q.ids.count == 3 && pb.string(forType: .string) == "second line", "a new copy joins the end; the next item stays on top")
    key = 0.01
    _ = pb.string(forType: .string)
    settle()
    // The picture: promised as a file, a PNG and a TIFF made only when asked.
    let tiff = pb.data(forType: .tiff), png = pb.data(forType: .png)
    check(q.pasted == 2 && png != nil && tiff.flatMap { NSImage(data: $0) }?.size.width ?? 0 > 0 && pb.pasteboardItems?.first?.types.contains(.fileURL) == true,
          "the picture: file, PNG and a TIFF made from it")
    settle()
    check(q.pasted == 3 && emptied == 1 && q.left == 0, "the last one pasted: the queue is empty (\(q.pasted), \(emptied))")
    // Closing: what was last on the clipboard stays as ordinary data, no longer promised.
    let count = pb.changeCount
    q.close()
    check(!q.isOpen && pb.changeCount != count && pb.pasteboardItems?.first?.types.contains(.fileURL) == true, "closed: the last item written out for real")
    // Closed with items left: the next one stays on the clipboard.
    q.open(); key = 100
    q.add([ids[3], ids[0]])
    q.close()
    check(pb.string(forType: .string) == "last" && q.asks == 0, "closed early: the next item stays, as ordinary data (no ask)")
    // Fast ⌘V in a row (his trial 2026-11-15 10:00: «быстро вставляю раз, два, три… она поломалась»): a press every
    // 90 ms, each read right after its key; every press gets the next item, none twice, none skipped. (On real apps in
    // `cs`: six ⌘V into Notes with rich text, 30-100 ms apart, pasted one to six in order.)
    q.open()
    let four = [ids[0], ids[1], ids[3], ids[0]]
    q.add(four)
    var got: [String] = []
    for _ in 0..<4 {
        _ = wait(0.09) { false }
        key = 0.003
        got.append(pb.string(forType: .string) ?? "-")
    }
    check(got == ["first line", "second line", "last", "first line"], "four presses 90 ms apart paste the four items in order: \(got)")
    _ = wait(0.3) { false }
    check(q.left == 0, "all four used (\(q.left) left)")
    q.close()
    // The same with the clocks half a second late, as on his Mac (his trial 2026-11-15 10:47: twenty «1» in Notes): the
    // key clock never shows a press after the item was placed, but ⌘ is held at every read.
    q.open()
    q.add(four)
    key = 100; cmd = true
    got = []
    for _ in 0..<4 {
        _ = wait(0.25) { false }
        got.append(pb.string(forType: .string) ?? "-")
    }
    check(got == ["first line", "second line", "last", "first line"], "⌘ held, late clocks: four presses paste the four in order: \(got)")
    // And with ⌘ let go and the clocks late, a read is no paste (another tool reading the clipboard).
    cmd = false
    _ = wait(0.3) { false }
    check(q.left == 0, "all four used (\(q.left) left)")
    q.close()
    q.open(); q.add([ids[0], ids[1]])
    _ = pb.string(forType: .string); _ = wait(0.3) { false }
    check(q.left == 2, "no ⌘, no fresh key or click: a read is not a paste (\(q.left) left)")
    q.close()
    // Newest first (Settings, «Paste Order»): 4, 3, 2, 1; a copy made while it waits goes first.
    q.newestFirst = true
    q.open(); key = 100
    q.add([ids[0]]); q.add([ids[1]])
    check(pb.string(forType: .string) == "second line" && q.pending == [1, 0], "newest first: the last copy is next")
    settle()   // that read had no key behind it: the item is promised anew before the real paste
    key = 0.01
    _ = pb.string(forType: .string)
    settle()
    key = 100
    q.add([ids[3]])
    let top = pb.string(forType: .string)
    check(q.pasted == 1 && top == "last" && q.pending == [2, 0], "a new copy goes first; the older one waits (\(q.pasted), \(top ?? "-"), \(q.pending))")
    q.close()
    // Rows picked in a list: their numbers are the order, whatever the setting; what waits comes after them.
    q.open(); key = 100
    q.add([ids[0]]); q.add([ids[3], ids[1]], numbered: true)
    check(q.pending == [1, 2, 0] && pb.string(forType: .string) == "last", "picked rows join by their numbers (\(q.pending))")
    q.close()
    // Copy as Plain Text joins as plain text (0.8: it never reached the queue before); the next item is its text alone.
    q.newestFirst = false
    q.open(); key = 100
    q.add([ids[0]], plain: true)
    check(pb.pasteboardItems?.first?.types.contains(.string) == true && pb.pasteboardItems?.first?.types.contains(.rtf) == false
          && pb.string(forType: .string) == "first line", "a plain copy in the queue is its plain text alone")
    // Copia's own paste writes the picks past the queue; resume() puts the queue's next item back.
    settle()
    pb.clearContents(); pb.setString("picked", forType: .string)
    q.resume()
    check(pb.string(forType: .string) == "first line", "after Copia's own paste the queue's next item is back")
    q.close()
    pb.releaseGlobally()
    try? FileManager.default.removeItem(at: dir)
}

/// 0.5, his review of 0.4: an item copied again, from anywhere or from Copia itself, moves to the top; one entry, not twins.
func orderTests() {
    let dir = tmpDir("order")
    defer { try? FileManager.default.removeItem(at: dir) }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let (st, ids) = seeded(dir, [(textSnap("alpha", app: "com.apple.Notes"), t0), (textSnap("beta"), t0.addingTimeInterval(60)),
                                 (imageSnap(testImage("P", (0.2, 0.4, 0.8))), t0.addingTimeInterval(120)),
                                 (Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/a.txt".utf8))], [Rep(type: furl, data: Data("file:///tmp/b.txt".utf8))]],
                                           source: "com.apple.finder"), t0.addingTimeInterval(180))])
    check(st.entries().map(\.id) == ids.reversed(), "newest first")
    // The same text from Safari, now with its HTML and RTF: the same entry, on top, with Safari's richer types.
    let rich = Snapshot(items: [[Rep(type: str, data: Data("alpha".utf8)), Rep(type: html, data: Data("<b>alpha</b>".utf8))]], source: "com.apple.Safari")
    let (e1, it1) = prepare(rich, dir: dir, at: t0.addingTimeInterval(300))!
    let id1 = st.add(e1, it1)
    check(id1 == ids[0], "the same text from another app is the same entry")
    check(st.entries().first?.id == ids[0] && st.entries().count == 4, "copied again, it moves to the top: \(st.entries().map(\.id))")
    check(st.reps(ids[0]).first?.contains { $0.type == html } == true, "the newer copy's types replace the old ones")
    check(st.entries().first?.app == "com.apple.Safari", "the app of the newer copy")
    // The same picture again (another app, same pixels), the same two files again.
    let (e2, it2) = prepare(imageSnap(testImage("P", (0.2, 0.4, 0.8)), app: "com.apple.Preview"), dir: dir, at: t0.addingTimeInterval(400))!
    check(st.add(e2, it2) == ids[2], "the same picture is the same entry")
    let (e3, it3) = prepare(Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/a.txt".utf8)), Rep(type: str, data: Data("a.txt".utf8))],
                                             [Rep(type: furl, data: Data("file:///tmp/b.txt".utf8))]], source: "com.apple.finder"), dir: dir, at: t0.addingTimeInterval(500))!
    check(st.add(e3, it3) == ids[3], "the same files are the same entry")
    let (e4, it4) = prepare(Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/b.txt".utf8))], [Rep(type: furl, data: Data("file:///tmp/a.txt".utf8))]],
                                     source: "com.apple.finder"), dir: dir, at: t0.addingTimeInterval(510))!
    check(st.add(e4, it4) != ids[3], "the same files in another order are another copy")
    check(st.entries().count == 5, "no twins: \(st.entries().count)")
    // Copied back from Copia: the picked move to the top, keeping their order among themselves.
    let before = st.entries().map(\.id)
    st.touch([before[4], before[2]], now: t0.addingTimeInterval(1000))
    let after = st.entries().map(\.id)
    check(Array(after.prefix(2)) == [before[2], before[4]], "used entries go to the top in the order they had: \(after) from \(before)")
    check(st.entries().first.map { abs($0.copied.timeIntervalSince1970 - (t0.timeIntervalSince1970 + 1000)) < 0.01 } == true, "the date shown is the last use")
    st.touch(after, now: t0.addingTimeInterval(2000))
    check(st.entries().map(\.id) == after, "⌘A ⌘C lifts the whole list without shuffling it")
    // Recently Deleted: a copy of the same thing brings it back, to the top.
    st.delete([ids[1]])
    let (e5, it5) = prepare(textSnap("beta", app: "com.apple.TextEdit"), dir: dir, at: t0.addingTimeInterval(3000))!
    check(st.add(e5, it5) == ids[1] && st.entries().first?.id == ids[1] && st.entries(deleted: true).isEmpty, "copied again, a deleted entry comes back on top")
    // An edited text is its new text: copying the old text again makes a new entry, the edit stays.
    st.edit(ids[1], plain: "beta, edited", rtf: nil)
    let (e6, it6) = prepare(textSnap("beta"), dir: dir, at: t0.addingTimeInterval(3100))!
    check(st.add(e6, it6) != ids[1], "the original text of an edited entry is a copy of its own")
    let (e7, it7) = prepare(textSnap("beta, edited"), dir: dir, at: t0.addingTimeInterval(3200))!
    check(st.add(e7, it7) == ids[1], "the edited text copied elsewhere and back is the edited entry")

    // A store of 0.4 (version 2, no content keys) with twins opens merged: the newest copy stays, with the latest date.
    let odir = tmpDir("order-old")
    defer { try? FileManager.default.removeItem(at: odir) }
    do {
        let (o, oids) = seeded(odir, [(textSnap("same", app: "com.apple.Notes"), t0), (textSnap("other"), t0.addingTimeInterval(10))])
        _ = o
        _ = oids
    }
    var db: OpaquePointer?
    sqlite3_open(odir.appendingPathComponent("copia.sqlite").path, &db)
    sqlite3_exec(db, """
        INSERT INTO entries(copied, app, kind, title, text, bytes, count, width, height, thumb, digest, concealed)
          SELECT copied + 100, 'com.apple.Safari', kind, title, text, bytes, count, width, height, thumb, 'twin', concealed FROM entries WHERE text = 'same';
        INSERT INTO reps(entry, item, type, data, file) SELECT (SELECT MAX(id) FROM entries), item, type, data, file FROM reps
          WHERE entry = (SELECT id FROM entries WHERE text = 'same' AND digest != 'twin');
        UPDATE entries SET ckey = NULL; PRAGMA user_version = 2;
        """, nil, nil, nil)
    sqlite3_close(db)
    let o2 = try! Store(dir: odir)
    let left = o2.entries()
    check(left.count == 2 && left.filter { $0.text == "same" }.count == 1, "0.4's twins merged on opening: \(left.map(\.text))")
    check(left.first?.text == "same" && left.first?.app == "com.apple.Safari", "the newest twin stays, on top")
    check(left.allSatisfy { $0.key != nil }, "every kept entry has its content key")
}

// MARK: capture

/// Promises a text and never gives it (`hang NAME`, a process of its own).
final class NeverGiven: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ p: NSPasteboard?, item: NSPasteboardItem, provideDataForType t: NSPasteboard.PasteboardType) { Thread.sleep(forTimeInterval: 60) }
}

/// Writes `write` to `pb` and waits for the monitor; returns what it captured (nil = nothing within `timeout`).
func captured(_ m: Monitor, _ pb: NSPasteboard, timeout: Double = 1.5, _ write: () -> Void) -> (Snapshot?, Double) {
    var got: Snapshot?
    m.onCopy = { got = $0 }
    let t0 = CFAbsoluteTimeGetCurrent()
    write()
    _ = wait(timeout) { got != nil }
    return (got, CFAbsoluteTimeGetCurrent() - t0)
}

func captureTests(_ pb: NSPasteboard, general: Bool) {
    let m = Monitor(pb)
    m.start()
    let dir = tmpDir("capture")
    var lat: [Double] = []

    // Twelve files from Finder = one entry with twelve items.
    let files = (1...12).map { i -> URL in
        let u = dir.appendingPathComponent("file \(i).txt"); try! Data("file \(i)".utf8).write(to: u); return u }
    var (s, t) = captured(m, pb) { pb.clearContents(); pb.writeObjects(files as [NSURL]) }
    lat.append(t)
    check(s?.items.count == 12 && s!.items.allSatisfy { $0.contains { $0.type == furl } }, "12 files = one copy of 12 items (\(s?.items.count ?? 0))")
    check(s.map { $0.items.flatMap { $0 }.allSatisfy { !isSynthesized($0.type) } } == true, "no system-made aliases kept")
    if let s, let (e, _) = prepare(s, dir: dir) {
        check(e.kind == .files && e.count == 12 && e.title == counted(12, "object|objects"), "files entry \(e.title)")
    }

    // Rich text: every type kept.
    (s, t) = captured(m, pb) {
        pb.clearContents()
        pb.writeObjects([item([(rtf, Data("{\\rtf1 {\\b bold} text}".utf8)), (html, Data("<b>bold</b> text".utf8)), (str, Data("bold text".utf8))])])
    }
    lat.append(t)
    check(Set(s?.items.first?.map(\.type) ?? []).isSuperset(of: [rtf, html, str]), "rich text: RTF, HTML and text kept \(s?.items.first?.map(\.type) ?? [])")

    // Several images in one copy: every one kept (ClipBook kept the first, Maccy let the last overwrite).
    let imgs = [testImage("A", (0.9, 0.2, 0.2)), testImage("B", (0.2, 0.7, 0.2)), testImage("C", (0.2, 0.3, 0.9))]
    (s, t) = captured(m, pb) { pb.clearContents(); pb.writeObjects(imgs.map { item([(png, $0)]) }) }
    lat.append(t)
    if let s, let (e, items) = prepare(s, dir: dir) {
        check(e.kind == .image && items.count == 3 && Set(items.compactMap { $0.first?.file }).count == 3, "three images = one entry of three")
    } else { check(false, "three images captured") }

    // Writes no person made are skipped; a password manager's copy is kept, marked concealed.
    for marker in ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "de.petermaurer.TransientPasteboardType"] {
        (s, _) = captured(m, pb, timeout: 0.8) { pb.clearContents(); pb.writeObjects([item([(str, Data("secret".utf8)), (marker, Data())])]) }
        check(s == nil, "\(marker) skipped")
    }
    (s, t) = captured(m, pb) { pb.clearContents(); pb.writeObjects([item([(str, Data("hunter2".utf8)), ("org.nspasteboard.ConcealedType", Data())])]) }
    check(s?.concealed == true, "concealed (password) kept")

    // Our own write: skipped by its count and by the marker inside the item.
    (s, _) = captured(m, pb, timeout: 0.8) {
        pb.clearContents(); pb.writeObjects([item([(str, Data("ours".utf8)), (NSPasteboard.PasteboardType.own.rawValue, Data("1".utf8))])])
    }
    check(s == nil, "own write skipped by its marker")
    (s, _) = captured(m, pb, timeout: 0.8) { pb.clearContents(); pb.setString("ours too", forType: .string); m.ownCount = pb.changeCount }
    check(s == nil, "own write skipped by its count")

    // Chromium's way: the count moves on an empty clear, the content comes later without a new count.
    (s, t) = captured(m, pb, timeout: 4) {
        pb.clearContents()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { pb.setString("late text", forType: .string) }
    }
    check(s.flatMap { String(data: $0.items[0][0].data!, encoding: .utf8) } == "late text", "empty read retried: late write caught after \(String(format: "%.2f", t)) s")

    // An app that promises and hangs holds up its own copy, not the ones made after it.
    if !general {
        Monitor.patience = 0.6
        let hung = Process(); hung.executableURL = URL(fileURLWithPath: argv[0]); hung.arguments = ["hang", pb.name.rawValue]
        let said = Pipe(); hung.standardOutput = said; try! hung.run(); _ = said.fileHandleForReading.availableData
        _ = wait(0.6) { false }   // seen, and being read
        (s, t) = captured(m, pb, timeout: 4) { pb.clearContents(); pb.setString("after the hung one", forType: .string) }
        check(s.flatMap { String(data: $0.items[0][0].data ?? Data(), encoding: .utf8) } == "after the hung one", "a copy made while another app hangs is recorded (\(String(format: "%.1f", t)) s)")
        hung.terminate(); hung.waitUntilExit()
        Monitor.patience = 5; _ = wait(0.3) { false }
    }

    // The copying app's own declaration wins over the app in front.
    (s, _) = captured(m, pb) { pb.clearContents(); pb.writeObjects([item([(str, Data("from KeePassXC".utf8)), ("org.nspasteboard.source", Data("org.keepassxc.keepassxc".utf8))])]) }
    check(s?.source == "org.keepassxc.keepassxc", "source from org.nspasteboard.source")

    m.stop()
    print(String(format: "capture latency (write → captured): %@ s", lat.map { String(format: "%.2f", $0) }.joined(separator: " / ")))
    try? FileManager.default.removeItem(at: dir)
}

// MARK: copy

func copyTests(_ pb: NSPasteboard) {
    // Out of a password manager's copy, the preview's ⌘C and ⌘X write text marked as that copy was.
    do {
        let tv = EntryTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        tv.string = "user hunter2 end"; tv.concealed = true
        tv.setSelectedRange(NSRange(location: 5, length: 7))
        check(tv.copyConcealed(to: pb), "a concealed selection is copied")
        check(pb.string(forType: .string) == "hunter2" && pb.types?.contains(.concealed) == true, "copied text is marked concealed: \(pb.types ?? [])")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        check(!tv.copyConcealed(to: pb) && pb.string(forType: .string) == "hunter2", "nothing selected leaves the pasteboard alone")
    }
    // A folder is counted while that is quick, and not at all when it is not.
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("copia-size-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data(count: 1234).write(to: dir.appendingPathComponent("a"))
        check(fileSize(dir) == 1234, "a small folder's size is its contents'")
        try? FileManager.default.removeItem(at: dir)
        let t = Date(); let big = fileSize(URL(fileURLWithPath: "/System/Library")); let took = Date().timeIntervalSince(t)
        check(big == nil && took < 1, "a huge folder is given up in a moment (\(took) s)")
    }
    let dir = tmpDir("copy")
    let now = Date()
    let imgs = [testImage("1", (0.9, 0.2, 0.2)), testImage("2", (0.2, 0.7, 0.2)), testImage("3", (0.2, 0.3, 0.9))]
    let files = (1...3).map { i -> URL in let u = dir.appendingPathComponent("doc \(i).pdf"); try! Data("x".utf8).write(to: u); return u }
    let filesSnap = Snapshot(items: files.map { [Rep(type: furl, data: Data($0.absoluteString.utf8))] }, source: "com.apple.finder")
    let rich = Snapshot(items: [[Rep(type: rtf, data: Data("{\\rtf1 {\\b bold}}".utf8)), Rep(type: html, data: Data("<b>bold</b>".utf8)),
                                 Rep(type: str, data: Data("bold".utf8))]], source: "com.apple.TextEdit")
    var specs: [(Snapshot, Date)] = imgs.enumerated().map { (imageSnap($1), now.addingTimeInterval(Double($0))) }
    specs += [(textSnap("first"), now.addingTimeInterval(10)), (textSnap("second"), now.addingTimeInterval(11)),
              (textSnap("third"), now.addingTimeInterval(12)), (filesSnap, now.addingTimeInterval(13)), (rich, now.addingTimeInterval(14))]
    let (st, ids) = seeded(dir, specs)
    func sel(_ k: [Int]) -> [(Entry, [[Rep]])] { k.map { i in (st.entries().first { $0.id == ids[i] }!, st.reps(ids[i])) } }
    let own = NSPasteboard.PasteboardType.own.rawValue

    // Three images picked 3, 1, 2: three items, each a real file + PNG + TIFF, in the picked order.
    var r = Copia.write(sel([2, 0, 1]), store: st, to: pb)
    var ty = types(pb)
    check(ty.count == 3 && ty.allSatisfy { Set($0).isSuperset(of: [furl, png, tiff, own]) }, "3 images = 3 items of file URL + PNG + TIFF \(ty)")
    check(r.urls == 3 && r.expected == 3, "file URLs verified after the write (\(r.urls)/\(r.expected))")
    let urls = (pb.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
    let order = urls.compactMap { try? Data(contentsOf: $0) }.map(sha)
    check(order == [2, 0, 1].map { sha(imgs[$0]) }, "images arrive in the picked order, as real files")
    check(urls.allSatisfy { $0.path.hasPrefix(dir.appendingPathComponent("paste").path) } && urls.map(\.lastPathComponent) == ["\(L("Image")) 1.png", "\(L("Image")) 2.png", "\(L("Image")) 3.png"],
          "temporary files in paste/, readable names \(urls.map(\.lastPathComponent))")
    let tiffBack = pb.pasteboardItems?.first?.data(forType: .tiff)
    check(tiffBack.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 400, "TIFF made on request")
    check(pb.pasteboardItems?.allSatisfy { $0.string(forType: .source) == (Bundle.main.bundleIdentifier ?? "com.geragaraza.copia") } == true, "source marked")

    // Three texts: one item, joined by a new line, in the picked order.
    r = Copia.write(sel([5, 3, 4]), store: st, to: pb)
    check(types(pb).count == 1 && pb.string(forType: .string) == "third\nfirst\nsecond", "texts joined into one item: \(pb.string(forType: .string) ?? "nil")")

    // One rich text: kept rich.
    r = Copia.write(sel([7]), store: st, to: pb)
    ty = types(pb)
    check(ty.count == 1 && Set(ty[0]).isSuperset(of: [rtf, html, str, own]), "one rich text keeps RTF and HTML \(ty)")

    // A Finder copy of three files: three items with their URLs, as Finder wrote them.
    r = Copia.write(sel([6]), store: st, to: pb)
    check(((pb.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []) == files, "files go back as the same file URLs")

    // Text + image + files: one write, one item per thing, the text where it was picked.
    r = Copia.write(sel([3, 0, 6]), store: st, to: pb)
    ty = types(pb)
    check(ty.count == 5 && ty[0].contains(str) && !ty[0].contains(furl) && ty[1].contains(png) && ty[2...].allSatisfy { $0.contains(furl) },
          "mixed selection: 5 items in order \(ty)")
    check(ty.allSatisfy { $0.contains(own) } && ty.count == (pb.pasteboardItems?.count ?? 0), "the marker sits inside the items, no item of its own")

    // A picture copied with its file (screenshot tools, Pixlift: file URL + PNG + TIFF) is read without the TIFF;
    // it goes back with one, made on request, and another process gets it (Qt reads images only from TIFF).
    let shotFile = dir.appendingPathComponent("shot.png"); try! imgs[1].write(to: shotFile)
    let withFile = Snapshot(items: [[Rep(type: furl, data: Data(shotFile.absoluteString.utf8)), Rep(type: png, data: imgs[1])]], source: "com.geragaraza.pixlift")
    let (wfe, wfi) = prepare(withFile, dir: dir)!
    let wfid = st.add(wfe, wfi)
    r = Copia.write([(st.entries().first { $0.id == wfid }!, st.reps(wfid))], store: st, to: pb)
    ty = types(pb)
    check(ty.count == 1 && Set(ty[0]).isSuperset(of: [furl, png, tiff]), "image with its file: file URL + PNG + TIFF \(ty)")
    let reader = Process()
    reader.executableURL = URL(fileURLWithPath: argv[0])
    reader.arguments = ["readtiff", pb.name.rawValue]
    let rpipe = Pipe(); reader.standardOutput = rpipe
    try! reader.run()
    _ = wait(5) { !reader.isRunning }   // our run loop must turn: the TIFF is made here when the other process asks
    let answer = String(data: rpipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    check(answer == "400", "another process reads the TIFF: \(answer ?? "nil") px wide")
    // The two-image copy of the trial shows a stack of its pictures, not a document icon (drawn: renders).

    // The monitor does not take our write back into the history.
    let m = Monitor(pb)
    var got = false
    m.onCopy = { _ in got = true }
    m.start()
    let w = Copia.write(sel([0, 1]), store: st, to: pb)
    m.ownCount = w.count
    _ = wait(0.8) { got }
    check(!got, "our copy is not recorded again")
    m.stop()
    try? FileManager.default.removeItem(at: dir)
}

// MARK: the Quick Look crash of 0.4 (on a real screen: in a test machine)

/// The approved mockup's content (round 3), newest last; the panel's renders and the trials' seed use it.
func mockSpecs() -> [(Snapshot, Date)] {
    // COPIA_RES: a copy readable by the agents' own session (cs), whose user can't enter his home.
    let res = ProcessInfo.processInfo.environment["COPIA_RES"] ?? "/Users/harazha/.local/share/clipboard/mock/res/"
    let day = Calendar.current.startOfDay(for: Date())
    func at(_ h: Int, _ m: Int, _ d: Int = 0) -> Date { day.addingTimeInterval(Double(d * 86400 + h * 3600 + m * 60)) }
    func txt(_ n: String) -> String { ((try? String(contentsOfFile: res + "text/\(n).txt", encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func shot(_ n: String) -> Data { try! Data(contentsOf: URL(fileURLWithPath: res + "shots/" + n)) }
    let video = URL(fileURLWithPath: res + "video.mp4")
    let twelve = (0..<12).map { URL(fileURLWithPath: res + (["bg-0.jpg", "bg-1.jpg", "aer_60.jpg", "img_Mac_Blue-0.jpg", "img_Mac_Purple-0.jpg", "video.mp4"][$0 % 6])) }
    let link = Snapshot(items: [[Rep(type: str, data: Data("https://geragaraza.com".utf8)), Rep(type: "public.url", data: Data("https://geragaraza.com".utf8)),
                                 Rep(type: "public.url-name", data: Data("Herman Harazha".utf8))]], source: "com.apple.Safari")
    func files(_ u: [URL], _ app: String) -> Snapshot { Snapshot(items: u.map { [Rep(type: furl, data: Data($0.absoluteString.utf8))] }, source: app) }
    return [
        (imageSnap(shot("2026-11-13 18-47-05.png"), app: "com.geragaraza.pixlift"), at(18, 47, -1)),
        (textSnap(txt("karenina"), app: "com.apple.iBooksX"), at(19, 12, -1)),
        (imageSnap(shot("2026-11-14 07-11-29.png")), at(7, 11)),
        (imageSnap(shot("2026-11-14 07-11-38.png")), at(7, 11)),
        (textSnap(txt("pageB")), at(7, 16)),
        (files(twelve, "com.apple.finder"), at(7, 20)),
        (files([video], "com.apple.finder"), at(7, 22)),
        (textSnap(txt("dictated"), app: "com.geragaraza.stt"), at(7, 24)),
        (link, at(7, 27)),
        (textSnap(txt("pageA")), at(7, 28)),
        (textSnap("#0A84FF", app: "com.apple.DigitalColorMeter"), at(7, 30)),
        (textSnap(txt("pageC")), at(7, 31)),
        (imageSnap(shot("2026-11-14 07-34-26.png")), at(7, 34)),
        // The trial's faults: several images in one copy, and two picture files with their data (a stack each).
        (Snapshot(items: [[Rep(type: png, data: shot("2026-11-14 07-11-29.png"))], [Rep(type: png, data: shot("2026-11-13 18-47-05.png"))],
                          [Rep(type: png, data: shot("2026-11-14 07-34-26.png"))]], source: "com.apple.Safari"), at(7, 36)),
        (files([URL(fileURLWithPath: res + "img_Mac_Blue-0.jpg"), URL(fileURLWithPath: res + "img_iMac_Orange-0.jpg")], "com.apple.finder"), at(7, 37)),
        (files([URL(fileURLWithPath: res + "answer.m4a")], "com.apple.finder"), at(7, 38)),
        (textSnap("#34C759", app: "com.apple.DigitalColorMeter"), at(7, 39, -2)),
    ]
}


/// His two crash reports of 0.4 (2026-11-14 17:38, 17:39): closing the panel while a Quick Look preview was open
/// aborted in PreviewController.dismiss() → -[QLPreviewView deactivate]. This drives the real panel and preview windows
/// through every way the preview ends, many times over: the leaving panel, Esc then the leaving panel, the arrows
/// moving to another item, dismiss twice, a video's player. 0.4 aborts in the first round; a pass means no abort.
func qlCrash() {
    let dir = tmpDir("ql")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (st, ids) = seeded(dir, mockSpecs())
    let pc = PanelController(store: st, monitor: nil)
    let image = ids[12], video = ids[6], shot2 = ids[2], text = ids[7]
    func row(_ id: Int64) -> Int { pc.rows.firstIndex { if case .entry(let i) = $0 { return pc.shown[i].id == id }; return false }! }
    func open(_ id: Int64) { pc.mouseDown(row: row(id), flags: [], clicks: 1); pc.togglePreview(); _ = wait(0.35) { false } }
    func show() { pc.show(); _ = wait(0.1) { false } }
    func hide() { pc.hide(); _ = wait(0.25) { !pc.isVisible && pc.window?.isVisible != true } }
    for round in 0..<12 {
        // ids[14]: two picture files, ids[15]: an audio file: the warm Quick Look view's own path (0.7).
        for id in [image, video, ids[14], ids[15]] {
            show(); open(id); check(pc.preview.isOpen, "round \(round): the preview opened"); hide()           // the panel leaves with it open
            show(); open(id); pc.closePreview(); _ = wait(0.3) { false }; hide()                              // Esc first, then the panel
            show(); open(id); pc.move(1, extending: false); _ = wait(0.1) { false }; hide()                   // the arrows load another item
            show(); open(id); pc.preview.dismiss(); pc.preview.dismiss(); hide()                              // twice
            show(); open(shot2); pc.mouseDown(row: row(id), flags: [], clicks: 1); _ = wait(0.1) { false }; hide()
        }
        show(); open(text); hide()
    }
    check(!pc.preview.isOpen, "the preview is closed at the end")
    // The video plays in AVKit's view with the inline controls (a scrubber): the player is there and seekable.
    show(); open(video)
    let pv = pc.preview.playerViewForTest
    check(pv?.controlsStyle == .inline, "a video shows AVKit's inline controls")
    if let p = pv?.player {
        p.seek(to: CMTime(seconds: 1, preferredTimescale: 600))
        _ = wait(1) { p.currentTime().seconds >= 0.9 }
        check(abs(p.currentTime().seconds - 1) < 0.1, "the video can be scrubbed: at \(p.currentTime().seconds) s")
    } else { check(false, "the video has a player") }
    hide()
    check(pc.preview.playerViewForTest == nil, "the player is let go when the panel leaves")
}

// MARK: main

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)   // no Dock icon while the tests draw
switch argv.count > 1 ? argv[1] : "" {
case "unit": unit()
case "capture":
    let pb = NSPasteboard(name: .init("com.geragaraza.copia.test.\(getpid())"))
    captureTests(pb, general: false); pb.releaseGlobally(); finish("capture")
case "copy":
    let pb = NSPasteboard(name: .init("com.geragaraza.copia.test.\(getpid())"))
    copyTests(pb); pb.releaseGlobally(); finish("copy")
case "qlcrash": qlCrash(); finish("qlcrash")
case "migrate" where argv.count == 3:   // opens a copy of a real history with this version's store: counts after migrating
    let st = try! Store(dir: URL(fileURLWithPath: argv[2]))
    let live = st.entries(), gone = st.entries(deleted: true)
    print("live \(live.count), recently deleted \(gone.count), keys \(live.filter { $0.key != nil }.count + gone.filter { $0.key != nil }.count)")
    exit(0)
case "hang" where argv.count == 3:   // capture's helper: an app that promised a text and hangs
    let p = NSPasteboard(name: .init(argv[2])), it = NSPasteboardItem(), never = NeverGiven()
    it.setDataProvider(never, forTypes: [.string]); p.clearContents(); p.writeObjects([it])
    print("ready"); fflush(stdout); RunLoop.main.run(until: Date(timeIntervalSinceNow: 60)); exit(0)
case "readtiff" where argv.count == 3:   // copy's helper: another process asking for the TIFF
    let d = NSPasteboard(name: .init(argv[2])).pasteboardItems?.first?.data(forType: .tiff)
    print(d.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide ?? 0); exit(0)
default:
    print("usage: copia-tests unit | capture | copy | qlcrash | migrate DIR"); exit(2)
}
