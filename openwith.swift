// Open With, there and back. An entry opened in another app is a file Copia made in paste/; what the person writes in it and
// saves is their own work, and it stayed in that hidden folder until a cleaning took it: the history went on giving the old
// text. So a saved file goes back into its entry, as an edit in the Space preview does: the copy as it was is kept once, and
// Revert to Original brings it back. Read when the person leaves the app they saved in, at the history's key, at launch and
// every hour.
import AppKit
import UniformTypeIdentifiers

enum OpenWith {
    /// The folders of paste/ made for Open With: «<id>_open-<uuid>».
    static func isFolder(_ d: URL) -> Bool { d.lastPathComponent.contains("_open-") }

    /// In each of them: how its files stood when they were handed out or last taken back (name, time and size; not told by times
    /// alone: a save a second after the last one is as much a save), whose they are and what that entry held then.
    private struct Note: Codable { var files: [String: String], entry: Int64, held: String, key: String?, concealed: Bool, taken = false, looked = false }
    private static let note = ".copia"

    /// `looked`: made for Quick Look, whose Open With button hands the same file on.
    static func handedOut(_ d: URL, _ e: Entry, looked: Bool) {
        write(Note(files: Dictionary(files(d).map { ($0.lastPathComponent, stamp($0)) }, uniquingKeysWith: { a, _ in a }), entry: e.id, held: e.digest, key: e.key, concealed: e.concealed, looked: looked), d)
    }
    private static func write(_ n: Note, _ d: URL) {
        try? JSONEncoder().encode(n).write(to: d.appendingPathComponent(note), options: .atomic)
    }
    private static func read(_ d: URL) -> Note? {
        (try? Data(contentsOf: d.appendingPathComponent(note))).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
    }

    /// Whose files a folder of paste/ holds: by its name, or the entry a save made of them since.
    static func owner(_ d: URL) -> Int64? { (isFolder(d) ? read(d)?.entry : nil) ?? Int64(d.lastPathComponent.prefix { $0 != "_" }) }

    /// Handed to another app, which may have it open for days: the folder lives a month. One only looked at, a day.
    static func open(_ d: URL) -> Bool { isFolder(d) && read(d).map { $0.taken || !$0.looked } ?? false }

    /// Something saved here was taken back: the person works in it, and its app may still have it open.
    static func worked(_ d: URL) -> Bool { read(d)?.taken == true }

    private static func files(_ d: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    /// The time and size of a file, or of what is in a package (.rtfd).
    private static func look(_ u: URL) -> (Date, Int) {
        let fm = FileManager.default
        let parts = [u.path] + ((try? fm.subpathsOfDirectory(atPath: u.path)) ?? []).map { u.path + "/" + $0 }
        let at = parts.compactMap { try? fm.attributesOfItem(atPath: $0) }
        return (at.compactMap { $0[.modificationDate] as? Date }.max() ?? .distantPast, at.reduce(0) { $0 + ($1[.size] as? Int ?? 0) })
    }
    private static func stamp(_ u: URL) -> String { let (t, n) = look(u); return "\(t.timeIntervalSince1970) \(n)" }

    /// Whether they came from a password manager.
    static func concealed(_ d: URL) -> Bool { read(d)?.concealed == true }

    /// The entry's files in the folder saved since, and when the last of them was; `all`: an export or a copy the person saved beside
    /// them too, which is not taken back but is theirs.
    static func saved(_ d: URL, all: Bool = false) -> (files: [URL], last: Date?) {
        guard let n = read(d) else { return ([], nil) }
        let new = files(d).filter { n.files[$0.lastPathComponent] != stamp($0) && (all || ours($0, n)) }
        return (new, new.map { look($0).0 }.max())
    }

    /// One of the files handed out, or a text saved under its name as another kind (TextEdit makes .rtf an .rtfd when a picture is
    /// put in). An editor's backup, an export or a copy saved beside it is not the entry's: the backup is the text as it was.
    private static func ours(_ u: URL, _ n: Note) -> Bool {
        let kinds: Set<String> = ["txt", "rtf", "rtfd"], name = u.lastPathComponent as NSString
        return n.files[name as String] != nil || kinds.contains(name.pathExtension.lowercased())
            && n.files.keys.contains { ($0 as NSString).deletingPathExtension == name.deletingPathExtension && kinds.contains(($0 as NSString).pathExtension) }
    }

    /// What could not be read is not read again until it is saved again.
    nonisolated(unsafe) private static var unreadable: [String: String] = [:]

    /// Takes what was saved back into the history: the entries it changed, and whether a file was saved only this moment (its
    /// app may still be writing) and is to be asked about again.
    @discardableResult
    static func takeBack(_ store: Store, now: Date = Date()) -> (changed: [Int64], soon: Bool) {
        let root = store.dir.appendingPathComponent("paste")
        var changed: [Int64] = [], soon = false
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.contains("_open-") {
            let d = root.appendingPathComponent(name)
            guard var n = read(d) else { continue }
            for u in saved(d).files.sorted(by: { look($0).0 < look($1).0 }) {
                if now.timeIntervalSince(look(u).0) < 0.5 { soon = true; continue }
                let s = stamp(u)
                guard unreadable[u.path] != s else { continue }
                let e = store.entry(n.entry)
                // The same words copied again from elsewhere are the same entry; edited here, words or styles, they are not what was handed out.
                let apart = e == nil || e?.deleted != nil || e?.digest != n.held && (e?.key == nil || e?.key != n.key || store.hasOriginal(n.entry))
                switch take(u, e, apart: apart, concealed: n.concealed, store) {
                case .unreadable: unreadable[u.path] = s; continue
                case .refused: continue   // a full disk: tried again
                case .same: break
                case .into(let id):
                    if !changed.contains(id) { changed.append(id) }
                    // Pictures of one copy that part from it each become an entry of their own, at every save.
                    if !apart || n.files.count == 1 || u.pathExtension.lowercased() != "png" { n.entry = id; if let e = store.entry(id) { n.held = e.digest; n.key = e.key } }
                }
                n.files[u.lastPathComponent] = s
                n.taken = true
                write(n, d)
            }
        }
        return (changed, soon)
    }

    private enum Taken { case into(Int64), same, unreadable, refused }

    /// Puts the file's content into its entry. The same content saved again changes nothing: it cost a page's text its HTML.
    /// `apart`: the entry was edited, reverted or deleted since the file was handed out. Neither text is thrown away
    /// then: the saved one is an entry of its own.
    private static func take(_ u: URL, _ e: Entry?, apart: Bool, concealed: Bool, _ store: Store) -> Taken {
        func alone(_ reps: [Rep]) -> Taken {
            guard let (new, items) = prepare(Snapshot(items: [reps], source: e?.app, concealed: e?.concealed ?? concealed), dir: store.dir) else { return .refused }
            let id = store.add(new, items)
            return id == 0 ? .refused : .into(id)
        }
        let ext = u.pathExtension.lowercased(), str = NSPasteboard.PasteboardType.string.rawValue, rtfType = NSPasteboard.PasteboardType.rtf.rawValue
        if ext == "png" {
            guard let d = try? Data(contentsOf: u), let png = d.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? d : pngData(d),
                  let src = CGImageSourceCreateWithData(png as CFData, nil), CGImageSourceCreateImageAtIndex(src, 0, nil) != nil else { return .unreadable }
            guard !apart, let e else { return alone([Rep(type: NSPasteboard.PasteboardType.png.rawValue, data: png)]) }
            guard let p = pictureItems(store.reps(e.id)).first(where: { $0.name == u.lastPathComponent }) else { return .unreadable }
            if store.data(p.rep) == png { return .same }
            return store.editPicture(e.id, item: p.item, png: png) ? .into(e.id) : .refused
        }
        if ext == "rtf" || ext == "rtfd" {
            guard let a = try? NSAttributedString(url: u, options: [.documentType: ext == "rtf" ? NSAttributedString.DocumentType.rtf : .rtfd], documentAttributes: nil), a.length > 0 else { return .unreadable }
            let all = NSRange(location: 0, length: a.length), plain = a.string.replacingOccurrences(of: "\u{FFFC}", with: "")
            let rtf = a.rtf(from: all, documentAttributes: [:]), rtfd = ext == "rtfd" ? a.rtfd(from: all, documentAttributes: [:]) : nil
            if let e, let now = styledText(store.reps(e.id), store: store), same(a, now) { return .same }
            guard !apart, let e else {
                return alone([Rep(type: str, data: Data(plain.utf8))] + (rtf.map { [Rep(type: rtfType, data: $0)] } ?? []) + (rtfd.map { [Rep(type: flatRTFD, data: $0)] } ?? []))
            }
            return store.edit(e.id, plain: plain, rtf: rtf, rtfd: rtfd) ? .into(e.id) : .refused
        }
        var enc = String.Encoding.utf8
        guard let t = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, usedEncoding: &enc)), !t.isEmpty else { return .unreadable }
        if t == e?.text { return .same }   // also of one made bold or deleted here: added, it would lose that, or come back
        guard !apart, let e else { return alone([Rep(type: str, data: Data(t.utf8))]) }
        return store.edit(e.id, plain: t, rtf: nil) ? .into(e.id) : .refused
    }

    /// The same words, styles and pictures (two attachments are never equal, whatever is in them).
    private static func same(_ a: NSAttributedString, _ b: NSAttributedString) -> Bool {
        func parts(_ s: NSAttributedString) -> (Data?, [Data?]) {
            let all = NSRange(location: 0, length: s.length)
            var pictures: [Data?] = []
            s.enumerateAttribute(.attachment, in: all) { v, _, _ in if let t = v as? NSTextAttachment { pictures.append(t.fileWrapper?.regularFileContents ?? t.contents) } }
            return (s.rtf(from: all, documentAttributes: [:]), pictures)
        }
        return a.string == b.string && parts(a) == parts(b)
    }

    static let flatRTFD = "com.apple.flat-rtfd"

    /// The styled text of a copy: with its pictures when it has some, else its RTF. Nil for one without styles, or made of several.
    static func styledText(_ reps: [[Rep]], store: Store) -> NSAttributedString? {
        guard reps.count == 1 else { return nil }
        func data(_ type: String) -> Data? { reps[0].first { $0.type == type }.flatMap(store.data) }
        if let d = data(flatRTFD), let a = NSAttributedString(rtfd: d, documentAttributes: nil), a.containsAttachments(in: NSRange(location: 0, length: a.length)) { return a }
        return data(NSPasteboard.PasteboardType.rtf.rawValue).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
    }

    /// The pictures of an entry with the names their files get (entryFiles) and the item each belongs to.
    static func pictureItems(_ reps: [[Rep]]) -> [(name: String, item: Int, rep: Rep)] {
        let png = NSPasteboard.PasteboardType.png.rawValue
        let pics = reps.enumerated().compactMap { i, r in r.first { $0.type == png && $0.file != nil }.map { (i, $0) } }
        return pics.enumerated().map { k, p in ((pics.count == 1 ? L("Image") : "\(L("Image")) \(k + 1)") + ".png", p.0, p.1) }
    }
}
