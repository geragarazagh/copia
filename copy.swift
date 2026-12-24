// Copying a selection back: the whole selection in ONE pasteboard write, and the person presses ⌘V where they want
// (Pasteboard report, A4; proved by the prototype 2026-11-14 in Telegram, Finder, Notes, Messages), so no app can read a
// half-changed clipboard between several pastes (the race that lost his images in ClipBook: rounds of clear, one image,
// ⌘V). Copia's own paste (Return, since 0.8: paste.swift) makes the same one write first, then sends one ⌘V.
import AppKit

enum Copia {
    /// The items of one write, in the order of the selection.
    /// - several entries that are all text: ONE item, their plain texts joined by a new line (his example: a dictated
    ///   message, then ten pages, pasted as one text);
    /// - otherwise every stored item of every entry, in order: an image as a real file URL + PNG + TIFF (Telegram takes
    ///   several images in one paste only as files, Qt reads an image only from TIFF, text views take the PNG); a file
    ///   as the copying app wrote it (Finder's own layout); a text with all its types, so rich text stays rich.
    static func items(_ sel: [(Entry, [[Rep]])], store: Store, providers: inout [TIFFProvider]) -> [NSPasteboardItem] {
        var out: [NSPasteboardItem] = []
        let plain = NSPasteboard.PasteboardType.string.rawValue
        let texts = sel.compactMap { e, items -> String? in
            guard [.text, .link, .color].contains(e.kind) else { return nil }
            // Every text of a copy made of several, as its row shows them.
            let own = items.compactMap { $0.first { $0.type == plain }.flatMap(store.data).flatMap { String(data: $0, encoding: .utf8) } }
            return own.isEmpty ? nil : own.joined(separator: "\n")
        }
        if sel.count > 1 && texts.count == sel.count {
            let it = NSPasteboardItem()
            it.setString(texts.joined(separator: "\n"), forType: .string)
            out.append(it)
        } else {
            let images = sel.reduce(0) { $0 + $1.1.filter(isImage).count }
            var k = 0
            for (e, items) in sel {
                let folder = pasteFolder(store, e.id)   // each entry its own: one erased takes only its files
                for reps in items {
                    // A table from a spreadsheet, a note from OneNote: styled words with a picture of them beside. It goes back
                    // as it came, with every type; as a picture file alone its words were gone. A bare name or caption beside a
                    // picture does not count: such pictures go as files, which chat apps need for several.
                    if isImage(reps), !hasOwnWords(reps, store: store), let r = reps.first(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue }), let f = r.file {
                        k += 1
                        let src = store.dir.appendingPathComponent(f)
                        // A real file that outlives the paste: Telegram reads it only when Send is pressed, maybe
                        // minutes later. Named readably, since Telegram shows names when sending as files. On APFS
                        // the copy is a clone: instant, no extra space.
                        let dst = folder.appendingPathComponent((images == 1 ? L("Image") : "\(L("Image")) \(k)") + ".png")
                        guard let d = try? Data(contentsOf: src) else { continue }   // its file is gone (gone, below)
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let it = NSPasteboardItem()
                        // No room on the disk for its file: the picture goes as data alone, not with the address of nothing.
                        if (try? FileManager.default.copyItem(at: src, to: dst)) != nil {
                            it.setString(dst.standardizedFileURL.absoluteString, forType: .fileURL)   // absolute: a relative URL writes nothing
                        }
                        it.setData(d, forType: .png)
                        // One picture alone also keeps what its own app wrote beside it (a Keynote object, a PDF): pasted back there it
                        // was a flat picture. Words, pages and addresses stay out: an app would take them for the picture.
                        if images == 1, sel.count == 1, items.count == 1 {
                            let common: Set<String> = ["public.png", "public.tiff", "public.html", "public.rtf", "com.apple.flat-rtfd", "com.apple.webarchive", "public.url", "public.url-name", "org.nspasteboard.source"]
                            for r in reps where !common.contains(r.type) && !r.type.hasSuffix("plain-text") && !r.type.hasPrefix("org.chromium") && !r.type.hasPrefix("com.apple.linkpresentation") {
                                if let v = store.data(r) { it.setData(v, forType: .init(r.type)) }
                            }
                        }
                        let p = TIFFProvider(png: src)
                        it.setDataProvider(p, forTypes: [.tiff])   // made only when an app asks: a 5K screenshot is 60 MB as TIFF
                        providers.append(p)
                        out.append(it)
                    } else {
                        let it = NSPasteboardItem()
                        for r in reps where r.type != NSPasteboard.PasteboardType.source.rawValue {
                            it.setData(store.data(r) ?? Data(), forType: .init(r.type))
                        }
                        // A picture copied with its file (a screenshot tool, Pixlift, the test CLI: file URL + PNG +
                        // TIFF) was read without the TIFF (the same picture as the PNG, often made on request and
                        // several times bigger). It goes back with one again, made when asked, since Qt apps read an
                        // image only from TIFF (the v0 trial 2026-11-14 found it missing).
                        let tiff = NSPasteboard.PasteboardType.tiff.rawValue
                        if !reps.contains(where: { $0.type == tiff }),
                           let r = reps.first(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue }) {
                            let p = r.file.map { TIFFProvider(png: store.dir.appendingPathComponent($0)) } ?? TIFFProvider(data: r.data ?? Data())
                            it.setDataProvider(p, forTypes: [.tiff])
                            providers.append(p)
                        }
                        out.append(it)
                    }
                }
            }
        }
        // A password manager's copy goes back marked as it came (nspasteboard.org's concealed marker, which capture
        // keeps in the entry, not as a stored type), so other clipboard tools skip it (security pass 2026-11-15).
        let concealed = sel.contains { $0.0.concealed }
        for it in out {
            if concealed { it.setString("", forType: .concealed) }
            it.setString("1", forType: .own)   // inside the same item: a marker item of its own would paste as an extra
            it.setString(Bundle.main.bundleIdentifier ?? "com.geragaraza.copia", forType: .source)
        }
        return out
    }

    /// The picks as plain text: every text, link, colour and file name, and the text in a picture, joined by a new line.
    /// Copy as Plain Text and Paste as Plain Text in both windows, and the paste queue's plain items.
    static func plainText(_ es: [Entry], store: Store? = nil) -> String {
        es.map { e -> String in
            guard e.kind != .image else { return pictureWords(own: e.hasText ? store?.text(e.id) ?? e.text : "", read: store?.pictureText(e.id)) }
            if !e.text.isEmpty || !e.hasText { return e.text }
            return store?.text(e.id) ?? ""
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whether Paste as Plain Text has something to give for these picks.
    static func hasPlainText(_ es: [Entry], store: Store) -> Bool {
        es.contains { $0.kind == .image ? !plainText([$0], store: store).isEmpty : $0.hasText }
    }

    /// Plain text in one write, marked as Copia's own; returns the pasteboard's count after it (the monitor skips it).
    @discardableResult
    static func writePlain(_ t: String, concealed: Bool = false, to pb: NSPasteboard = .general) -> Int {
        clear(pb, concealed: concealed)
        let it = NSPasteboardItem()
        it.setString(t, forType: .string)
        if concealed { it.setString("", forType: .concealed) }
        it.setString("1", forType: .own)
        it.setString(Bundle.main.bundleIdentifier ?? "com.geragaraza.copia", forType: .source)
        pb.writeObjects([it])
        return pb.changeCount
    }

    /// A new write; a concealed one stays on this Mac (Universal Clipboard would carry a password to the iPhone).
    static func clear(_ pb: NSPasteboard, concealed: Bool) {
        if concealed { pb.prepareForNewContents(with: .currentHostOnly) } else { pb.clearContents() }
    }

    /// Nothing is left of any of the picks: files moved or deleted since they were copied, pictures whose file is gone. A paste
    /// of them did nothing, or left the clipboard empty, without a word. A file on another disk is not looked at: a disk
    /// asleep or a server gone would hold the key for seconds. Only «no such file» counts, not «not allowed to look».
    static func gone(_ es: [Entry], store: Store) -> Bool {
        func lost(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) != 0 && errno == ENOENT }
        return !es.isEmpty && es.allSatisfy { e in
            switch e.kind {
            case .image:
                let reps = store.reps(e.id), pics = OpenWith.pictureItems(reps)
                return !pics.isEmpty && !reps.contains { hasOwnWords($0, store: store) } && pics.allSatisfy { lost(store.dir.appendingPathComponent($0.rep.file!).path) }
            case .files:
                let paths = entryFiles(e, store: store).map(\.path)
                return !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/Volumes/") && lost($0) }
            default: return false
            }
        }
    }

    static func hasOwnWords(_ reps: [Rep], store: Store) -> Bool {
        guard reps.contains(where: { [NSPasteboard.PasteboardType.html.rawValue, NSPasteboard.PasteboardType.rtf.rawValue].contains($0.type) }) else { return false }
        return reps.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }.flatMap(store.data)
            .flatMap { String(data: $0, encoding: .utf8) }.map { !pictureWords(own: $0, read: nil).isEmpty } ?? false
    }

    static func isImage(_ reps: [Rep]) -> Bool {
        !reps.contains { $0.type == NSPasteboard.PasteboardType.fileURL.rawValue }
            && reps.contains { $0.type == NSPasteboard.PasteboardType.png.rawValue && $0.file != nil }
    }

    /// Writes the selection; returns the pasteboard's count after the write (the monitor skips it) and how many
    /// file URLs came through. The file URLs are counted after writing and the write is made once more if any is
    /// missing: once in the prototype the third of three images arrived without its URL, and every repeat was fine.
    @discardableResult
    static func write(_ sel: [(Entry, [[Rep]])], store: Store, to pb: NSPasteboard = .general) -> (count: Int, urls: Int, expected: Int) {
        var expected = 0, got = 0
        for attempt in 0..<2 {
            var providers: [TIFFProvider] = []
            let items = items(sel, store: store, providers: &providers)
            expected = items.filter { $0.types.contains(.fileURL) }.count
            clear(pb, concealed: sel.contains { $0.0.concealed })
            pb.writeObjects(items)
            TIFFProvider.live = providers
            got = (pb.pasteboardItems ?? []).filter { $0.types.contains(.fileURL) }.count
            if got >= expected || attempt == 1 { break }
        }
        return (pb.changeCount, got, expected)
    }

    /// A new folder in paste/ for files made of an entry. Its name begins with the id, so an erased entry's files are found
    /// (cleanPasteFolder(of:)).
    static func pasteFolder(_ store: Store, _ id: Int64, toEdit: Bool = false) -> URL {
        store.dir.appendingPathComponent("paste").appendingPathComponent("\(id)_\(toEdit ? "open-" : "")\(UUID().uuidString)")
    }

    /// Whether somebody saved into this folder of paste/ after Copia made it: a text opened with Open With and written in.
    private static func written(_ d: URL, all: Bool = false) -> Date? {
        if OpenWith.isFolder(d) { return OpenWith.saved(d, all: all).last }
        let made = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        // 5 s: Copia's own write of a large text ends after its folder was made.
        return ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
            .flatMap { $0.timeIntervalSince(made) > 5 ? $0 : nil }
    }

    /// Temporary paste files live 24 h, through a launch too: a picture waiting in a Telegram draft is read from its file only
    /// at Send. `launch`: those of a password manager's copy go then, and those of an entry that is gone. A file saved into by
    /// another app and not taken back (openwith.swift) is a person's own work: it stays 30 days. `held`: files the clipboard still names, which
    /// it does after Copia was started anew, by an update too; without them the next ⌘V of a picture gave nothing.
    static func cleanPasteFolder(_ store: Store, launch: Bool, held: [URL] = [], byAge: Bool = true, now: Date = Date()) {
        let root = store.dir.appendingPathComponent("paste")
        let fm = FileManager.default
        let keep = Set(held.map { $0.deletingLastPathComponent().lastPathComponent })
        for d in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] where !keep.contains(d.lastPathComponent) {
            let v = try? d.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            // One open in another app lives a month from the last save taken back, which touches its folder: its document may stand
            // open for days, and with the folder gone the next save went nowhere. A password's a day all the same.
            let made = max(v?.creationDate ?? .distantPast, OpenWith.isFolder(d) ? v?.contentModificationDate ?? .distantPast : .distantPast)
            let e = launch ? OpenWith.owner(d).flatMap(store.entry) : nil, secret = e?.concealed == true || OpenWith.concealed(d)
            if let saved = written(d, all: !secret), now.timeIntervalSince(saved) < 30 * 86400 { continue }
            if launch && (e == nil && !OpenWith.worked(d) || secret) || (byAge || secret) && now.timeIntervalSince(made) > (!secret && OpenWith.open(d) ? 30 : 1) * 86400 { try? fm.removeItem(at: d) }
        }
    }

    /// The files made of erased entries, but for one somebody wrote in.
    static func cleanPasteFolder(_ store: Store, of ids: [Int64]) {
        let gone = Set(ids)
        let root = store.dir.appendingPathComponent("paste")
        for d in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where OpenWith.owner(d).map(gone.contains) == true && written(d) == nil {
            try? FileManager.default.removeItem(at: d)
        }
    }

    /// The files Copia's own last write put on the clipboard, if it is still there.
    static func filesOnClipboard(_ pb: NSPasteboard = .general) -> [URL] {
        (pb.pasteboardItems ?? []).filter { $0.types.contains(.own) }.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
    }
}

/// Gives the TIFF of an image when an app asks for it.
final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    /// The providers of the current clipboard content, kept alive until the next write replaces them.
    nonisolated(unsafe) static var live: [TIFFProvider] = []
    /// Makes the promised pictures now: copia-cli is gone a moment after its write, and a promise dies with it.
    static func keepPromises(on pb: NSPasteboard = .general) { for it in pb.pasteboardItems ?? [] { _ = it.data(forType: .tiff) } }
    let png: URL?, data: Data?
    init(png: URL) { self.png = png; data = nil }
    init(data: Data) { png = nil; self.data = data }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let src = png.map({ CGImageSourceCreateWithURL($0 as CFURL, nil) }) ?? data.map({ CGImageSourceCreateWithData($0 as CFData, nil) }),
              let src else { return }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.tiff" as CFString, 1, nil) else { return }
        CGImageDestinationAddImageFromSource(dst, src, 0, nil)
        if CGImageDestinationFinalize(dst) { item.setData(out as Data, forType: .tiff) }
    }
}
