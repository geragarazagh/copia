// Text in copied pictures (picturetext.swift, ocr.swift):
//   pictureTests()                      in `unit`: the store's side, the found line, search speed with pictures' text
//   copia-tests pictures APP            real reading by APP's `--read-pictures`: ru, uk, en; old pictures wait for a
//                                       quiet Mac; a stalled reader; background priority; the reader leaves
//   copia-tests readerfaults APP [CASE]  readers that die, stall, fail or lose their parent; pictures too small to
//                                       read: the app outlives them, the queue goes on (review of 2026-12-13)
//   copia-tests pictureburst APP DIR [N]  N (50) pictures of DIR copied one after another, as a burst of screenshots:
//                                       the reader's CPU (efficiency and performance cores), energy, memory; the app's
//   copia-tests picturerender OUT       a panel row and a big-window icon and list row of a match, light and dark, drawn
//                                       off-screen (no window) into OUT
import AppKit
import Darwin

/// A picture of text lines, as a screenshot would hold them: black on white, the system font.
func textPicture(_ lines: [String], points: CGFloat = 15, width: Int = 1400) -> Data {
    let font = NSFont.systemFont(ofSize: points * 2)
    let lineH = Int(ceil(font.ascender - font.descender + font.leading) + 10)
    let h = 60 + lineH * lines.count
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: width, height: h).fill()
    for (i, l) in lines.enumerated() {
        NSAttributedString(string: l, attributes: [.font: font, .foregroundColor: NSColor.black])
            .draw(at: NSPoint(x: 30, y: h - 30 - lineH * (i + 1)))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func pictureTests() {
    let dir = tmpDir("pictures")
    let s = try! Store(dir: dir)
    let now = Date()
    // A copied picture, a Pixlift screenshot (its file and the picture's own bytes), a Finder copy of a file (its
    // address only), a file with a picture that is not an image file, and a text.
    let pic = textPicture(["hello"])
    let (ie, iit) = prepare(imageSnap(pic), dir: dir, at: now)!
    let img = s.add(ie, iit)
    let shotURL = "file:///tmp/2026-12-13%2010-00-00.png"
    let (pe, pit) = prepare(Snapshot(items: [[Rep(type: furl, data: Data(shotURL.utf8)), Rep(type: png, data: pic)]], source: "com.geragaraza.pixlift"),
                            dir: dir, at: now.addingTimeInterval(-1))!
    let shot = s.add(pe, pit)
    let (fe, fit) = prepare(Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/notes.txt".utf8))]], source: "com.apple.finder"),
                            dir: dir, at: now.addingTimeInterval(-2))!
    let finder = s.add(fe, fit)
    let (de, dit) = prepare(Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/report.pdf".utf8)), Rep(type: png, data: pic)]], source: "com.apple.finder"),
                            dir: dir, at: now.addingTimeInterval(-3))!
    let pdf = s.add(de, dit)
    let (te, tit) = prepare(textSnap("a plain text about invoices"), dir: dir, at: now.addingTimeInterval(-4))!
    let text = s.add(te, tit)

    check(s.picturesToRead(limit: 10) == [img, shot, finder, pdf], "pictures to read: images and files, newest first, no text (\(s.picturesToRead(limit: 10)))")
    check(s.pictureSources(img)?.pictures.count == 1, "a copied picture is read")
    check(s.pictureSources(shot)?.pictures.count == 1, "a screenshot file with its picture is read from the picture it brought")
    check(s.pictureSources(finder)?.pictures.isEmpty == true, "a Finder copy of a file: nothing to read, the file is never opened")
    check(s.pictureSources(pdf)?.pictures.isEmpty == true, "picture data beside a file that is no image (its icon): not read")
    let (ge, git) = prepare(Snapshot(items: [[Rep(type: furl, data: Data("file:///tmp/photo.png".utf8)), Rep(type: png, data: pic)]], source: "com.apple.finder"),
                            dir: dir, at: now.addingTimeInterval(-5))!
    let finderPhoto = s.add(ge, git)
    check(s.pictureSources(finderPhoto)?.pictures.isEmpty == true, "a Finder copy of an image file: its icon is not read")
    check(s.needsPictureText(img) && !s.needsPictureText(text), "needs: a picture yes, a text no")

    let d = s.entry(img)!.digest
    s.setPictureText(img, digest: d, text: "Счёт № 42 от поставщика\nInvoice total 1 250,00\nЇжак ґречно просив")
    s.setPictureText(shot, digest: "not its digest", text: "stale")
    check(s.pictureText(img) != nil && s.pictureText(shot) == nil, "text kept only for the content it was read from")
    check(!s.needsPictureText(img) && s.picturesToRead(limit: 10) == [shot, finder, pdf, finderPhoto], "a read picture leaves the queue")
    check(s.search("invoice").contains(img) && s.search("invoice").contains(text), "the ordinary search finds a picture's text")
    check(s.search("СЧЕТ").contains(img), "case and ё/е as the rest of the search")
    check(s.search("ЇЖАК").contains(img) && s.search("ґречно").contains(img), "Ukrainian letters")
    check(s.searchWithPictures("invoice").byPicture == [img], "a row shows the picture's line only where the picture alone matched")
    check(s.searchWithPictures("image").byPicture.isEmpty, "a title match is a title match")
    s.delete([img]); check(!s.needsPictureText(img) && !s.picturesToRead(limit: 10).contains(img), "Recently Deleted is not read")
    s.undelete([img])
    // Copied again with other pictures (the same key would merge; another content replaces): read again.
    s.delete([img]); s.erase([img])
    check(s.pictureText(img) == nil, "erased: its text goes with it")

    // The found line: the match kept in sight, its range exact.
    let long = "Lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor ПАУЭРБАНК incididunt"
    let f = foundLine("first line\n" + long, "пауэрбанк")!
    check(f.text.hasPrefix("…") && (f.text as NSString).substring(with: f.match) == "ПАУЭРБАНК", "the line is cut before a far match (\(f.text))")
    check((f.text as NSString).substring(to: f.match.location).count <= foundLead + 2, "the match starts within the row's first characters")
    let g = foundLine("Самолёт вылетает в 10:40", "самолет")!
    check((g.text as NSString).substring(with: g.match) == "Самолёт" && !g.text.hasPrefix("…"), "ё/е and case in the found line")
    check(foundLine("nothing here", "zzz") == nil, "no line without the query")
    // A long word before the match: the cut goes into it rather than back to its start, or the match leaves the row.
    let url = foundLine("GET https://api.example.com/v2/accounts/12345/invoices/total", "total")!
    check((url.text as NSString).substring(with: url.match) == "total" && url.match.location <= foundLead + 1,
          "a match after a long word stays in the row's first characters (\(url.text), at \(url.match.location))")
    let icon = foundLine("Підтвердження заборгованості перед постачальником оплачено", "оплачено", lead: foundLeadShort)!
    check((icon.text as NSString).substring(with: icon.match) == "оплачено" && icon.match.location <= foundLeadShort + 1,
          "in an icon's two lines too (\(icon.text), at \(icon.match.location))")
    // A query longer than the shown line (the field takes 1 000 characters): the part in sight is highlighted.
    let words400 = (0..<60).map { "слово\($0)" }.joined(separator: " ")
    let longQ = foundLine("Начало " + words400 + " конец", words400)!
    check(longQ.match.length > 0 && NSMaxRange(longQ.match) <= (longQ.text as NSString).length,
          "a match running past the shown line is highlighted as far as it shows (\(longQ.match), \((longQ.text as NSString).length))")
    let t = foundTitle(g, font: .systemFont(ofSize: 14), color: .labelColor)
    var r = NSRange()
    check(t.attribute(.backgroundColor, at: 0, effectiveRange: &r) as? NSColor == NSColor.findHighlightColor && r == g.match,
          "the match on the system's find highlight, nothing else (\(r))")

    // A text's row shows the match too: its title when the word is there, else the line below that holds it.
    let deepE = prepare(textSnap("Protocol of Monday\n\nPresent: everybody but two, who sent their notes by mail\n\tРахунок за жовтень: 1 200\nEnd"), dir: dir, at: now)!
    let deep = s.entry(s.add(deepE.0, deepE.1))!
    var fl = FoundLines(); fl.reset("рахунок", ids: [])
    let dl = fl.line(deep, store: s)
    check(dl?.text == "Рахунок за жовтень: 1 200" && dl?.match == NSRange(location: 0, length: 7), "the line deep in a text (\(String(describing: dl)))")
    fl.reset("monday", ids: [])
    check(fl.line(deep, store: s)?.text == shownTitle(deep), "a match in the title: the title itself, marked")
    fl.reset("", ids: [])
    check(fl.line(deep, store: s) == nil, "no search: the title as ever")

    // Search speed with pictures' text: 5 000 texts and 1 000 screenshots of 180 words each (his 50 screenshots held
    // 176 words on average, read 2026-12-13).
    let sdir = tmpDir("picsearch")
    let ss = try! Store(dir: sdir)
    let words = ["пауэрбанк", "самолёт", "аккумулятор", "ноутбук", "Telegram", "screenshot", "power", "bank", "заряд", "порт"]
    for i in 0..<5000 {
        var t = ""; for k in 0..<180 { t += words[(i * 7 + k * 3) % words.count] + " " }
        let (e, it) = prepare(textSnap(t + "уникум\(i)"), dir: sdir, at: now.addingTimeInterval(Double(-i)))!
        ss.add(e, it)
    }
    let shotPic = textPicture(["x"])
    var shots: [(Int64, String)] = []
    for i in 0..<1000 {
        var e = prepare(imageSnap(shotPic), dir: sdir, at: now.addingTimeInterval(Double(-6000 - i)))!
        e.0.digest = "shot\(i)"; e.0.key = "i:shot\(i)"   // a thousand different screenshots
        let id = ss.add(e.0, e.1)
        // OCR text comes in short lines, as a screen holds them: eight words a line.
        var t = ""; for k in 0..<180 { t += words[(i * 3 + k * 7) % words.count] + (k % 8 == 7 ? "\n" : " ") }
        shots.append((id, t + "картинка\(i)"))
    }
    let sc = PanelController(store: ss, monitor: nil, onScreen: false)
    let queries = ["к", "ка", "кар", "картинка999", "самолёт"]
    /// Each query 5 times, the median: the search, then the found lines of a screenful of rows, as drawing makes them.
    func measure() -> [Double] {
        sc.reload()
        return queries.map { q in
            var runs: [Double] = []
            for _ in 0..<5 {
                sc.view.field.stringValue = q
                let t0 = CFAbsoluteTimeGetCurrent(); sc.filter()
                for e in sc.shown.prefix(12) { _ = sc.found.line(e, store: ss) }
                runs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
            return runs.sorted()[2]
        }
    }
    let without = measure()
    for (id, t) in shots { ss.setPictureText(id, digest: ss.entry(id)!.digest, text: t) }
    let with = measure()
    sc.view.field.stringValue = "картинка999"; sc.filter()
    check(sc.shown.count == 1 && sc.found.ids.count == 1, "a picture's word found in 6 000 entries (\(sc.shown.count), \(sc.found.ids.count))")
    let added = zip(with, without).map { $0 - $1 }
    check(added.allSatisfy { $0 < 8 }, "the pictures' text adds under half a frame to a key (\(added))")
    let ms = { (l: [Double]) in l.map { String(format: "%.1f", $0) }.joined(separator: " / ") }
    print("search, 5 000 texts + 1 000 screenshots, keys «\(queries.joined(separator: "», «"))»: \(ms(without)) ms without their text, \(ms(with)) ms with it")
    for d in [dir, sdir] { try? FileManager.default.removeItem(at: d) }
}

// MARK: real reading

/// The reader's own rusage while it lives (it is gone after `linger`): CPU on all cores and on the performance cores,
/// energy, the largest memory it took.
struct ReaderUse { var cpu = 0.0, pcpu = 0.0, energyJ = 0.0, peakMB = 0.0 }

func readerUse(_ pid: Int32) -> ReaderUse? {
    var ri = rusage_info_v6()
    let r = withUnsafeMutablePointer(to: &ri) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
    guard r == 0 else { return nil }
    var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
    let ns = { (t: UInt64) in Double(t) * Double(tb.numer) / Double(tb.denom) / 1e9 }
    return ReaderUse(cpu: ns(ri.ri_user_time + ri.ri_system_time), pcpu: ns(ri.ri_user_ptime + ri.ri_system_ptime),
                     energyJ: Double(ri.ri_energy_nj) / 1e9, peakMB: Double(ri.ri_lifetime_max_phys_footprint) / 1048576)
}

func ownUse() -> (cpu: Double, footprintMB: Double) {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    var info = task_vm_info_data_t(); var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return (Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6, Double(info.phys_footprint) / 1048576)
}

/// Runs the main run loop until the reader is idle, sampling its use; nil on timeout.
func waitReading(_ timeout: Double, sample: (ReaderUse) -> Void = { _ in }) -> Bool {
    wait(timeout) {
        if let pid = PictureText.shared.readerPID, let u = readerUse(pid) { sample(u) }
        return PictureText.shared.idle
    }
}

func picturesLive(app: String) {
    let dir = tmpDir("readlive")
    let s = try! Store(dir: dir)
    let pt = PictureText.shared
    pt.executable = URL(fileURLWithPath: app).appendingPathComponent("Contents/MacOS/Copia")
    var quiet = false
    pt.mayReadOld = { quiet }
    PictureText.linger = 3
    // An old picture, kept before reading existed: waits for a quiet Mac.
    let (oe, oit) = prepare(imageSnap(textPicture(["Старый скриншот: квитанция об оплате", "Old receipt for the power bank"])), dir: dir,
                            at: Date().addingTimeInterval(-3600))!
    let old = s.add(oe, oit)
    pt.start(store: s)
    var use = ReaderUse()
    _ = wait(3) { false }
    check(s.pictureText(old) == nil && pt.readerPID == nil, "an old picture is not read while the Mac is in use")

    // New copies: read at once, one after another.
    let shots: [(String, [String])] = [
        ("ru", ["Ещё вчера съёмка шла по плану, жёлтый свет.", "Пауэрбанк на 20 000 мАч заряжает ноутбук"]),
        ("uk", ["Їжак ґречно просив у бджоли ще трохи меду.", "Квитки на потяг Інтерсіті до Києва"]),
        ("en", ["The quick brown fox jumps over the lazy dog.", "Invoice total due by Friday"]),
    ]
    var ids: [String: Int64] = [:]
    for (i, (lang, lines)) in shots.enumerated() {
        let (e, it) = prepare(imageSnap(textPicture(lines)), dir: dir, at: Date().addingTimeInterval(Double(i)))!
        let id = s.add(e, it)
        ids[lang] = id
        pt.want(id, kind: .image)
    }
    let t0 = Date()
    let ok = waitReading(600) { _ in
        if let pid = pt.readerPID, let u = readerUse(pid) { use = u }
    }
    check(ok, "three new pictures read (\(Int(Date().timeIntervalSince(t0))) s)")
    print("read in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s:")
    for (lang, _) in shots { print("  \(lang): \(s.pictureText(ids[lang]!)?.replacingOccurrences(of: "\n", with: " | ") ?? "nil")") }
    // Background priority keeps a process on the efficiency cores: its time on the performance cores stays near none.
    check(use.cpu > 0 && use.pcpu <= use.cpu * 0.05, String(format: "the reader works on the efficiency cores (%.2f s of %.2f s on performance cores)", use.pcpu, use.cpu))
    print(String(format: "reader: CPU %.2f s, on performance cores %.2f s, energy %.2f J, memory at most %.0f MB", use.cpu, use.pcpu, use.energyJ, use.peakMB))
    // Vision before macOS 14 has no «ґ» (measured on 13.7.4: «Іжак гречно»), so there the word is found as it was read.
    let gr = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)) ? "ґречно" : "гречно"
    for (q, lang) in [("съёмка", "ru"), ("ПАУЭРБАНК", "ru"), ("жёлтый", "ru"), (gr, "uk"), ("Інтерсіті", "uk"), ("бджоли", "uk"),
                      ("lazy dog", "en"), ("invoice", "en")] {
        check(s.search(q).contains(ids[lang]!), "found «\(q)» in the \(lang) picture")
    }
    check(s.pictureText(old) == nil, "the old picture still waits")
    // The reader leaves once nothing comes.
    check(wait(PictureText.linger + 8) { pt.readerPID == nil }, "the reader is gone \(PictureText.linger) s after the last picture")
    // A quiet Mac: the old one is read too (the timer looks once a minute; the next run of next() is enough here).
    quiet = true
    let (ne, nit) = prepare(imageSnap(textPicture(["kick"])), dir: dir, at: Date())!
    pt.want(s.add(ne, nit), kind: .image)
    check(waitReading(300) && s.pictureText(old)?.contains("квитанция") == true, "an old picture is read on a quiet Mac (\(s.pictureText(old) ?? "nil"))")

    // The self-test the reader runs after an update passes with this reading: a failing one would rebuild Vision's
    // model cache (a 30 s+ compile) three times after every update.
    let problem = PictureReader.runAsync { await selfTest() } ?? "no answer"
    check(problem == nil, "the self-test cards read right: \(problem ?? "")")

    // A reader that never answers: the picture is given up after two tries, the queue goes on.
    PictureText.timeout = 2
    pt.executable = URL(fileURLWithPath: "/usr/bin/yes")
    let (be, bit) = prepare(imageSnap(textPicture(["stalled"])), dir: dir, at: Date())!
    let bad = s.add(be, bit)
    pt.want(bad, kind: .image)
    check(waitReading(30), "a stalled reader does not hold the queue")
    check(s.pictureText(bad) == nil && s.needsPictureText(bad), "the stalled picture stays unread for the next start")
    check(wait(PictureText.linger + 8) { pt.readerPID == nil }, "the stalled reader was ended")
    try? FileManager.default.removeItem(at: dir)
}

/// Random pixels as a PNG: no text, and megabytes, far past the 64 KB a pipe holds.
func noisePicture(_ side: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    arc4random_buf(rep.bitmapData!, rep.bytesPerRow * side)
    return rep.representation(using: .png, properties: [:])!
}

/// Readers that break, and pictures a reader cannot read: the app (here this test process) must outlive every one,
/// and the queue go on. Each case on a store of its own; CASE runs one (a case that hangs the old code alone).
func readerFaults(app: String, only: String?) {
    let real = URL(fileURLWithPath: app).appendingPathComponent("Contents/MacOS/Copia")
    let pt = PictureText.shared
    pt.mayReadOld = { false }
    PictureText.linger = 1
    PictureText.timeout = 3
    PictureText.checkTimeout = 3
    let bin = tmpDir("readers")
    func script(_ name: String, _ body: String) -> URL {
        let u = bin.appendingPathComponent(name)
        try! body.write(to: u, atomically: true, encoding: .utf8)
        chmod(u.path, 0o755)
        return u
    }
    let big = noisePicture(900)
    func run(_ name: String, _ body: (Store) -> Void) {
        guard only == nil || only == name else { return }
        print("case \(name)")
        let dir = tmpDir("fault-\(name)")
        let s = try! Store(dir: dir)
        pt.start(store: s)
        body(s)
        _ = wait(PictureText.linger + 5) { pt.readerPID == nil }
        try? FileManager.default.removeItem(at: dir)
    }
    func copy(_ s: Store, _ items: [Data]) -> Int64 {
        let (e, it) = prepare(Snapshot(items: items.map { [Rep(type: png, data: $0)] }, source: "com.geragaraza.pixlift"), dir: s.dir, at: Date())!
        let id = s.add(e, it)
        pt.want(id, kind: e.kind)
        return id
    }

    // A reader that dies before it reads: writing a picture into its closed pipe must not kill the app (SIGPIPE).
    run("dies") { s in
        pt.executable = URL(fileURLWithPath: "/usr/bin/true")
        let id = copy(s, [big])
        check(waitReading(30), "a reader that dies: the queue goes on, the app lives")
        check(s.needsPictureText(id), "its picture stays unread for the next start")
    }
    // A reader that never reads its input (stuck at its start or in the self-test): the write of a picture bigger
    // than a pipe holds must end at the picture's limit, not wait for ever.
    let sleeper = script("sleeper", "#!/bin/sh\nexec /bin/sleep 600\n")
    run("stalls") { s in
        pt.executable = sleeper
        let id = copy(s, [big])
        let t0 = Date()
        check(waitReading(4 * PictureText.timeout + 10), "a reader that never reads: given up within the limit (\(Int(Date().timeIntervalSince(t0))) s)")
        check(s.needsPictureText(id), "its picture stays unread for the next start")
    }
    // The self-test is marked done only once a reader started for it has answered: a reader killed during it runs
    // it again in the next process.
    run("check") { s in
        pt.executable = sleeper
        _ = copy(s, [textPicture(["first"])])
        check(waitReading(4 * PictureText.timeout + 10), "the stalled reader is given up")
        check(s.setting("pictures.checked") == nil, "a self-test that never answered is not marked done (\(s.setting("pictures.checked") ?? "nil"))")
        pt.executable = real
        PictureText.timeout = 120; PictureText.checkTimeout = 480
        let id = copy(s, [textPicture(["Second copy after the self-test"])])
        check(waitReading(300) && s.pictureText(id)?.contains("Second") == true, "the next reader reads (\(s.pictureText(id) ?? "nil"))")
        check(s.setting("pictures.checked") == pictureCheckStamp(), "and its self-test is marked done")
        PictureText.timeout = 3; PictureText.checkTimeout = 3
    }
    // Vision failing on a picture: tried again in a new process, as the reader's comment says.
    let log = bin.appendingPathComponent("pids").path
    let failing = script("failing", """
        #!/usr/bin/perl
        $| = 1; binmode STDIN; binmode STDOUT;
        while (read(STDIN, my $w, 4) == 4) {
            my $n = unpack("V", $w); my $got = 0;
            while ($got < $n) { my $r = read(STDIN, my $b, $n - $got); last if !$r; $got += $r }
            open(my $f, ">>", "\(log)"); print $f "$$\\n"; close($f);
            print "\\xff\\xff\\xff\\xff";
        }
        """)
    run("fails") { s in
        pt.executable = failing
        let id = copy(s, [textPicture(["fails"])])
        check(waitReading(30), "a failing reader: the queue goes on")
        let pids = Set(((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n"))
        check(pids.count == 2, "the second try in a new process (\(pids.count) processes)")
        check(s.needsPictureText(id), "the picture stays unread for the next start")
    }
    // A picture too small to hold text (a tracking pixel, a divider) beside one that holds it: the text is kept.
    run("tiny") { s in
        pt.executable = real
        PictureText.timeout = 120; PictureText.checkTimeout = 480
        let tiny = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        let id = copy(s, [tiny, textPicture(["Invoice beside a tracking pixel"]), Data("not a picture".utf8)])
        check(waitReading(300), "a copy with a tiny picture is read")
        check(s.pictureText(id)?.contains("Invoice") == true, "the readable picture's text is kept (\(s.pictureText(id) ?? "nil"))")
        PictureText.timeout = 3; PictureText.checkTimeout = 3
    }
    // A picture stored turned, with an orientation that turns it upright (a photo's EXIF, a TIFF's tag): read whole.
    // The reader passes it as stored and Vision turns it (review 2026-12-13 thought it went in sideways unread).
    run("rotated") { s in
        pt.executable = real
        PictureText.timeout = 120; PictureText.checkTimeout = 480
        let src = CGImageSourceCreateWithData(textPicture(["Rotated receipt total 4815"]) as CFData, nil)!
        let up = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        // Stored upside down; orientation 3 («bottom right») turns it back for display.
        let ctx = CGContext(data: nil, width: up.width, height: up.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: CGFloat(up.width), y: CGFloat(up.height)); ctx.rotate(by: .pi)
        ctx.draw(up, in: CGRect(x: 0, y: 0, width: up.width, height: up.height))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyOrientation: 3] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let back = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(out, nil)!, 0, nil) as? [CFString: Any]
        check(back?[kCGImagePropertyOrientation] as? Int == 3, "the picture keeps its orientation")
        let shown = CGImageSourceCreateThumbnailAtIndex(CGImageSourceCreateWithData(out, nil)!, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4000] as CFDictionary)!
        check(shown.width == up.width && shown.height == up.height, "and shows upright (\(shown.width)×\(shown.height))")
        let id = copy(s, [out as Data])
        check(waitReading(300) && s.pictureText(id)?.contains("4815") == true, "read upright (\(s.pictureText(id) ?? "nil"))")
        PictureText.timeout = 3; PictureText.checkTimeout = 3
    }
    // A picture put back from Recently Deleted before it was read: read once it is back, though nothing else is
    // waiting (the minute's check is off then).
    run("restored") { s in
        pt.executable = real
        PictureText.timeout = 120; PictureText.checkTimeout = 480
        pt.mayReadOld = { true }
        s.restored = { _ in pt.restored() }
        let (e, it) = prepare(imageSnap(textPicture(["Put back from Recently Deleted"])), dir: s.dir, at: Date())!
        let id = s.add(e, it)
        s.delete([id])
        _ = wait(1) { false }
        check(pt.idle && pt.readerPID == nil, "a deleted picture is not read")
        s.undelete([id])
        check(waitReading(300) && s.pictureText(id)?.contains("Recently") == true, "put back, it is read (\(s.pictureText(id) ?? "nil"))")
        pt.mayReadOld = { false }
        PictureText.timeout = 3; PictureText.checkTimeout = 3
    }
    // Copia quits or crashes while its reader works: the reader goes with it, not minutes later.
    if only == nil || only == "orphan" {
        print("case orphan")
        let p = Process(), out = Pipe(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The reader's input stays open (a background job's would be /dev/null): only its parent's end can end it.
        p.arguments = ["-c", "\"$0\" --read-pictures --check <&3 & echo $!; exec /bin/sleep 600", real.path]
        p.standardOutput = out; p.standardInput = input
        // fd 3 of the shell: the input pipe, handed to the reader as its stdin.
        p.arguments![1] = "exec 3<&0; " + p.arguments![1]
        try! p.run()
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = Int32(line) ?? 0
        _ = wait(1) { false }
        check(child > 0 && kill(child, 0) == 0, "the reader runs under its parent (\(line))")
        kill(p.processIdentifier, SIGKILL); p.waitUntilExit()
        let gone = wait(5) { kill(child, 0) != 0 }
        check(gone, "the reader ends with its parent")
        if !gone { kill(child, SIGKILL) }
        try? input.fileHandleForWriting.close()
    }
    try? FileManager.default.removeItem(at: bin)
}

/// A burst of screenshots copied one after another, as Pixlift or ⇧⌃⌘4 would put them on the clipboard.
func pictureBurst(app: String, from: String, count: Int) {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: from)) ?? []).filter { $0.hasSuffix(".png") }.sorted().prefix(count)
    let dir = tmpDir("burst")
    let s = try! Store(dir: dir)
    let pt = PictureText.shared
    pt.executable = URL(fileURLWithPath: app).appendingPathComponent("Contents/MacOS/Copia")
    pt.mayReadOld = { false }
    // An everyday burst: the once-per-update self-test is behind it (copia-tests pictures runs it).
    s.setSetting("pictures.checked", pictureCheckStamp())
    pt.start(store: s)
    let before = ownUse()
    var peak = ReaderUse(), readers = Set<Int32>(), totals: [Int32: ReaderUse] = [:]
    let t0 = Date()
    var added: [Int64] = []
    for (i, f) in files.enumerated() {
        let d = try! Data(contentsOf: URL(fileURLWithPath: from).appendingPathComponent(f))
        let (e, it) = prepare(imageSnap(d), dir: dir, at: t0.addingTimeInterval(Double(i)))!
        let id = s.add(e, it)
        added.append(id)
        pt.want(id, kind: .image)
        _ = wait(0.25) { false }   // copies a quarter of a second apart (Copia's own poll)
    }
    let ok = waitReading(3600) { u in
        if let pid = pt.readerPID { readers.insert(pid); totals[pid] = u }
        peak.peakMB = max(peak.peakMB, u.peakMB)
    }
    let wall = Date().timeIntervalSince(t0)
    let after = ownUse()
    let sum = totals.values.reduce(ReaderUse()) { ReaderUse(cpu: $0.cpu + $1.cpu, pcpu: $0.pcpu + $1.pcpu, energyJ: $0.energyJ + $1.energyJ, peakMB: 0) }
    let words = added.compactMap { s.pictureText($0) }.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
    check(ok && added.allSatisfy { s.pictureText($0) != nil }, "every picture of the burst read")
    print(String(format: """
        burst of %d screenshots: all read %.0f s after the first copy; reader processes %d
          reader CPU %.1f s (on performance cores %.1f s), energy %.1f J (%.3f %% of a 100 Wh battery), memory at most %.0f MB
          the app itself: CPU %.2f s for the copies and the queue, memory %.0f → %.0f MB; %d words found
        """, files.count, wall, readers.count, sum.cpu, sum.pcpu, sum.energyJ, sum.energyJ / 360_000 * 100, peak.peakMB,
                 after.cpu - before.cpu, before.footprintMB, after.footprintMB, words))
    try? FileManager.default.removeItem(at: dir)
}

// MARK: how a match looks

/// A panel row, a big-window icon and a list name cell showing a match, drawn into bitmaps with no window.
func pictureRender(out: String) {
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    let dir = tmpDir("prender")
    let s = try! Store(dir: dir)
    let pic = textPicture(["Пауэрбанк Anker 737, 24 000 мАч", "Счёт № 42 от 12.12.2026", "Итого к оплате: 3 499 грн"], points: 22, width: 900)
    let (e, it) = prepare(imageSnap(pic), dir: dir, at: Date())!
    let id = s.add(e, it)
    s.setPictureText(id, digest: s.entry(id)!.digest, text: "Пауэрбанк Anker 737, 24 000 мАч\nСчёт № 42 от 12.12.2026\nИтого к оплате: 3 499 грн")
    let entry = s.entry(id)!
    for (q, tag) in [("счет", "start"), ("к оплате", "middle")] {
        let found = foundLine(s.pictureText(id)!, q)!
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (sel, sname) in [(false, ""), (true, "-selected")] {
                let c = EntryCell()
                c.frame = NSRect(x: 0, y: 0, width: panelSize.width, height: rowH)
                c.appearance = NSApp.appearance
                c.show(entry, store: s, found: found)
                c.update(selected: sel, badge: nil, focused: true)
                let back = Backdrop(frame: c.frame)
                back.color = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)
                back.appearance = NSApp.appearance
                back.addSubview(c)
                NSApp.appearance?.performAsCurrentDrawingAppearance {
                    let rep = back.bitmapImageRepForCachingDisplay(in: back.bounds)!
                    back.cacheDisplay(in: back.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])!
                        .write(to: URL(fileURLWithPath: out + "/row-\(tag)-\(dark ? "dark" : "light")\(sname).png"))
                }
            }
        }
    }
    // The big window: an icon of the Icons view and a name cell of the List view, the same match.
    let short = foundLine(s.pictureText(id)!, "к оплате", lead: foundLeadShort)!
    let long = foundLine(s.pictureText(id)!, "к оплате")!
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let it = IconItem()
        let size = IconItem.size(side: 64)
        it.view.frame = NSRect(origin: .zero, size: size)
        it.show(entry, store: s, side: 64, deleted: false, found: short)
        let nc = NameCell()
        nc.frame = NSRect(x: 0, y: size.height + 8, width: 300, height: 24)
        nc.textField?.stringValue = "Image"
        nc.found = long
        let back = Backdrop(frame: NSRect(x: 0, y: 0, width: 300, height: size.height + 40))
        back.color = dark ? NSColor(white: 0.12, alpha: 1) : .white
        back.appearance = NSApp.appearance
        back.addSubview(it.view); back.addSubview(nc)
        nc.layoutSubtreeIfNeeded(); it.view.layoutSubtreeIfNeeded()
        NSApp.appearance?.performAsCurrentDrawingAppearance {
            let rep = back.bitmapImageRepForCachingDisplay(in: back.bounds)!
            back.cacheDisplay(in: back.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/window-\(dark ? "dark" : "light").png"))
        }
    }
    try? FileManager.default.removeItem(at: dir)
}

/// A plain backdrop for off-screen drawing (no layer: a view with none draws through cacheDisplay outside any window).
final class Backdrop: NSView {
    var color = NSColor.white
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) { color.setFill(); bounds.fill() }
}
