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

    /// In each of them, how its files stood when they were handed out or last taken back: name, time and size. Not told by times
    /// alone: a save a second after the last one is as much a save.
    private static let note = ".copia"

    static func handedOut(_ d: URL) {
        write(Dictionary(files(d).map { ($0.lastPathComponent, stamp($0)) }, uniquingKeysWith: { a, _ in a }), d)
    }
    private static func write(_ n: [String: String], _ d: URL) {
        try? JSONEncoder().encode(n).write(to: d.appendingPathComponent(note), options: .atomic)
    }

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

    /// Files of the folder saved since, and when the last of them was.
    static func saved(_ d: URL) -> (files: [URL], last: Date?) {
        let known = (try? Data(contentsOf: d.appendingPathComponent(note))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        let new = files(d).filter { known[$0.lastPathComponent] != stamp($0) }
        return (new, new.map { look($0).0 }.max())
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
            let d = root.appendingPathComponent(name), new = saved(d).files
            guard !new.isEmpty, let id = Int64(name.prefix { $0 != "_" }) else { continue }
            var took = false
            for u in new {
                if now.timeIntervalSince(look(u).0) < 0.5 { soon = true; continue }
                let s = stamp(u)
                guard unreadable[u.path] != s, let e = store.entry(id) else { continue }
                if take(u, e, store) { took = true } else { unreadable[u.path] = s }
            }
            guard took else { continue }
            var known = [String: String]()
            for u in files(d) where unreadable[u.path] != stamp(u) && now.timeIntervalSince(look(u).0) >= 0.5 { known[u.lastPathComponent] = stamp(u) }
            write(known, d)
            changed.append(id)
        }
        return (changed, soon)
    }

    /// True when the file's content is the entry's now.
    private static func take(_ u: URL, _ e: Entry, _ store: Store) -> Bool {
        if e.kind == .image {
            guard let d = try? Data(contentsOf: u), let png = d.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? d : pngData(d),
                  let src = CGImageSourceCreateWithData(png as CFData, nil), CGImageSourceCreateImageAtIndex(src, 0, nil) != nil,
                  let item = pictureItems(store.reps(e.id)).first(where: { $0.name == u.lastPathComponent })?.item else { return false }
            return store.editPicture(e.id, item: item, png: png)
        }
        guard e.kind != .files else { return false }
        let ext = u.pathExtension.lowercased()
        if ext == "rtf" || ext == "rtfd" {   // TextEdit makes the second of the first when a picture is put in
            guard let a = try? NSAttributedString(url: u, options: [.documentType: ext == "rtf" ? NSAttributedString.DocumentType.rtf : .rtfd], documentAttributes: nil), a.length > 0 else { return false }
            let all = NSRange(location: 0, length: a.length)
            return store.edit(e.id, plain: a.string.replacingOccurrences(of: "\u{FFFC}", with: ""), rtf: a.rtf(from: all, documentAttributes: [:]),
                              rtfd: ext == "rtfd" ? a.rtfd(from: all, documentAttributes: [:]) : nil)
        }
        var enc = String.Encoding.utf8
        guard let t = (try? String(contentsOf: u, encoding: .utf8)) ?? (try? String(contentsOf: u, usedEncoding: &enc)), !t.isEmpty else { return false }
        return store.edit(e.id, plain: t, rtf: nil)
    }

    /// The pictures of an entry with the names their files get (entryFiles) and the item each belongs to.
    static func pictureItems(_ reps: [[Rep]]) -> [(name: String, item: Int, rep: Rep)] {
        let png = NSPasteboard.PasteboardType.png.rawValue
        let pics = reps.enumerated().compactMap { i, r in r.first { $0.type == png && $0.file != nil }.map { (i, $0) } }
        return pics.enumerated().map { k, p in ((pics.count == 1 ? L("Image") : "\(L("Image")) \(k + 1)") + ".png", p.0, p.1) }
    }
}
